#!/bin/sh
# FFmpeg generates non-musical fixtures and independently decodes every output.
set -eu
root="$(cd "$(dirname "$0")/.." && pwd)"
base="${BFFMPEG_TEST_ROOT:-${TMPDIR:-/tmp}}"
mkdir -p "$base"
work="$(mktemp -d "$base/wav.XXXXXX")"
echo "WAV evidence in $work"
cd "$work"
encode="$root/build/bffmpeg"
probe="$root/build/bffprobe"

# Distinct seeded noise on each channel exposes permutation and accidental downmix.
# 4097 frames exercise a one-frame FLAC tail and odd-byte 24-bit mono padding.
matrix() {
    depth=$1 channels=$2 layout=$3
    name="$depth-$channels-$layout"
    raw="s${depth}le"
    sources='' inputs='' c=0
    while test "$c" -lt "$channels"; do
        sources="${sources}anoisesrc=r=48000:d=0.1:a=0.2:seed=$((73 + c))[a$c];"
        inputs="${inputs}[a$c]"
        c=$((c + 1))
    done
    ffmpeg -v error -f lavfi -i "${sources}${inputs}join=inputs=$channels:channel_layout=$layout" \
        -af atrim=end_sample=4097 -c:a "pcm_$raw" "$name.wav"
    PATH=/nonexistent "$probe" "$name.wav" > "$name.json"
    jq -e --arg codec "pcm_$raw" --argjson depth "$depth" --argjson channels "$channels" '
        .codec_name==$codec and .bits_per_sample==$depth and .sample_rate==48000 and
        .channels==$channels and .samples_per_channel==4097
    ' "$name.json" >/dev/null
    PATH=/nonexistent "$encode" -i "$name.wav" "$name.flac"
    PATH=/nonexistent "$encode" -i "$name.flac" "$name-back.wav"
    for file in "$name.wav" "$name.flac" "$name-back.wav"; do
        ffprobe -v error -show_entries stream=codec_name,channels,channel_layout,bits_per_sample,bits_per_raw_sample,sample_rate,time_base,duration_ts \
            -of json "$file" > "$file.json"
        case "$file" in *.wav) codec="pcm_$raw" ;; *) codec=flac ;; esac
        # Classic 16-bit mono and stereo WAV need no explicit speaker mask.
        jq -e --arg codec "$codec" --argjson depth "$depth" --arg layout "$layout" --argjson channels "$channels" '
            (.streams|length)==1 and (.streams[0] |
                .codec_name==$codec and .channels==$channels and .time_base=="1/48000" and
                .sample_rate=="48000" and .duration_ts==4097 and
                ((.bits_per_raw_sample // .bits_per_sample)|tonumber)==$depth and
                (.channel_layout==$layout or
                 (.channel_layout==null and $depth==16 and $channels<=2 and $codec=="pcm_s16le")))
        ' "$file.json" >/dev/null
        ffmpeg -v error -xerror -i "$file" -c:a "pcm_$raw" -f "$raw" "$file.raw"
    done
    test "$(wc -c < "$name.wav.raw")" -eq "$((4097 * channels * depth / 8))"
    cmp "$name.wav.raw" "$name.flac.raw"
    cmp "$name.wav.raw" "$name-back.wav.raw"
}

for bits in 16 24; do
    matrix "$bits" 1 mono
    matrix "$bits" 2 stereo
    matrix "$bits" 3 3.0
    matrix "$bits" 4 quad
    matrix "$bits" 5 '5.0(side)'
    matrix "$bits" 6 '5.1(side)'
    matrix "$bits" 6 5.1
    matrix "$bits" 7 6.1
    matrix "$bits" 8 7.1
done
matrix 32 2 stereo
# FFmpeg needs the experimental flag to encode true 32-bit FLAC on some versions.
ffmpeg -v error -i 32-2-stereo.wav -strict experimental -c:a flac -sample_fmt s32 -bits_per_raw_sample 32 independent.flac
PATH=/nonexistent "$encode" -i independent.flac independent.wav
ffmpeg -v error -xerror -i independent.wav -c:a pcm_s32le -f s32le independent.raw
cmp 32-2-stereo.wav.raw independent.raw
echo 'PASS 19 WAV/FLAC profiles, channel masks, bit-exact PCM, probes and independent 32-bit FLAC'

# Preserve silence in the right channel while resampling nonzero seeded noise on the left.
ffmpeg -v error -f lavfi -i 'anoisesrc=r=48000:d=0.1:a=0.2:seed=119' \
    -af 'pan=stereo|c0=c0|c1=0*c0' -c:a pcm_s16le isolated.wav
PATH=/nonexistent "$encode" -i isolated.wav -ar 44100 converted.wav
PATH=/nonexistent "$probe" converted.wav > converted.json
jq -e '.sample_rate==44100 and .samples_per_channel==4410 and .channels==2 and .bits_per_sample==16' converted.json >/dev/null
ffprobe -v error -show_entries stream=codec_name,time_base,duration_ts,channels -of json converted.wav > converted.ref.json
jq -e '.streams[0] | .codec_name=="pcm_s16le" and .time_base=="1/44100" and .duration_ts==4410 and .channels==2' \
    converted.ref.json >/dev/null
for c in 0 1; do
    ffmpeg -v error -xerror -i converted.wav -af "pan=mono|c0=c$c" -f s16le "channel-$c.raw"
    test "$(wc -c < "channel-$c.raw")" -eq 8820
done
ffmpeg -v error -f lavfi -i 'anullsrc=r=44100:d=0.1:cl=mono' -f s16le silence.raw
cmp silence.raw channel-1.raw
if cmp -s silence.raw channel-0.raw; then echo 'resampling silenced both channels' >&2; exit 1; fi

# The same audio through WAV and FLAC must produce the same rounded, drained output.
PATH=/nonexistent "$encode" -i 16-1-mono.wav -ar 44100 mono.wav
PATH=/nonexistent "$encode" -i 16-1-mono.flac -ar 44100 mono.flac
for file in mono.wav mono.flac; do
    ffmpeg -v error -xerror -i "$file" -f s16le "$file.raw"
    test "$(wc -c < "$file.raw")" -eq 7528
done
cmp mono.wav.raw mono.flac.raw
PATH=/nonexistent "$encode" -i 16-2-stereo.wav -ar 48000 identity.wav
ffmpeg -v error -xerror -i identity.wav -f s16le identity.raw
cmp 16-2-stereo.wav.raw identity.raw

ffmpeg -v error -i isolated.wav -c:a pcm_f32le floating.wav
ffmpeg -v error -i 24-3-3.0.wav -c:a pcm_s32le unsupported.wav
head -c 98 16-2-stereo.wav > truncated.wav
PATH=/nonexistent "$probe" floating.wav > floating.json
jq -e '.codec_name=="pcm_f32le" and .samples_per_channel==4800' floating.json >/dev/null
refuse() {
    status=0
    PATH=/nonexistent "$@" >refused.stdout 2>refused.stderr || status=$?
    test "$status" = 2 || { cat refused.stderr >&2; echo "expected media refusal for $*" >&2; exit 1; }
    test ! -s refused.stdout
    test -s refused.stderr
    test ! -e bad.flac
    test ! -e bad.wav
}
refuse "$probe" truncated.wav
for file in truncated.wav floating.wav unsupported.wav; do
    refuse "$encode" -i "$file" bad.flac
done
for rate in 0 1000 384001 invalid; do
    refuse "$encode" -i isolated.wav -ar "$rate" bad.wav
done
refuse "$encode" -i 16-3-3.0.wav -ar 44100 bad.wav
refuse "$encode" -i 24-2-stereo.wav -ar 44100 bad.wav
echo 'PASS resampling clocks, channel isolation, identity, WAV/FLAC agreement and ten refusal cases'
