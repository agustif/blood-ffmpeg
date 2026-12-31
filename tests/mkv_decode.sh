#!/bin/bash
# Keep the reference encoders and decoders outside the Blood process.
set -euo pipefail
export LC_ALL=C
root="$(cd "$(dirname "$0")/.." && pwd)"
base="${BFFMPEG_TEST_ROOT:-${TMPDIR:-/tmp}}"
mkdir -p "$base"
work="$(mktemp -d "$base/interop.XXXXXX")"
echo "Matroska decode evidence in $work"
cd "$work"
tool="$root/build/bffmpeg"

# The video ends before the two distinct noise channels. Both outputs must drain.
ffmpeg -v error -f lavfi -i testsrc2=s=160x96:r=25:d=0.96 \
    -f lavfi -i 'anoisesrc=r=48000:d=1:a=0.1:seed=17' -f lavfi -i 'anoisesrc=r=48000:d=1:a=0.07:seed=19' \
    -filter_complex '[1:a][2:a]amerge=inputs=2,asplit=2[pcm][aac]' \
    -map 0:v -pix_fmt yuv420p -f rawvideo frames.yuv -map '[pcm]' -f s16le stereo.pcm \
    -map 0:v -map '[aac]' -c:v libx264 -threads:v 1 -preset medium -profile:v high -g 12 -bf 2 \
    -x264-params b-adapt=0:scenecut=0:slices=2 -c:a aac -profile:a aac_low -b:a 160k original.mp4
test "$(stat -f %z frames.yuv)" -eq 552960
test "$(stat -f %z stereo.pcm)" -eq 192000

PATH=/nonexistent "$tool" -s 160x96 -r 25 -i frames.yuv -i stereo.pcm native.mkv
ffmpeg -v error -f rawvideo -video_size 160x96 -pix_fmt yuv420p -framerate 25 -i frames.yuv \
    -f s16le -ar 48000 -ac 2 -i stereo.pcm -map 0:v -map 1:a -c:v ffv1 -level 3 -coder range_def \
    -context 0 -g 6 -slices 4 -slicecrc 1 -c:a flac -frame_size 4096 independent.mkv
PATH=/nonexistent "$tool" -i original.mp4 -c copy copied.mkv

inspect() {
    ffprobe -v error -show_data_hash sha256 -show_packets -show_streams -of json "$1" > "$1.json"
}
for file in native.mkv independent.mkv original.mp4 copied.mkv; do
    inspect "$file"
    ffmpeg -v error -xerror -i "$file" -map 0:v:0 -fps_mode passthrough -pix_fmt yuv420p -f rawvideo "$file.ref.yuv" \
        -map 0:a:0 -f s16le "$file.ref.pcm"
    PATH=/nonexistent "$tool" -i "$file" -an -f rawvideo "$file.yuv"
    PATH=/nonexistent "$tool" -i "$file" -vn -f s16le "$file.pcm"
    /usr/bin/cmp "$file.ref.yuv" "$file.yuv"
done

for file in native.mkv independent.mkv; do
    /usr/bin/cmp frames.yuv "$file.yuv"
    /usr/bin/cmp stereo.pcm "$file.pcm"
    /usr/bin/cmp stereo.pcm "$file.ref.pcm"
    jq -e '[.streams[].codec_name]==["ffv1","flac"] and
        ([.packets[] | select(.codec_type=="video")] | length)==24 and
        ([.packets[] | select(.codec_type=="audio")] | length)==12' "$file.json" > /dev/null
done
# This independent FFV1 v3 control needs entropy state across non-keyframes.
jq -e '[.packets[] | select(.codec_type=="video" and (.flags | contains("K"))) | .pts]==[0,240,480,720]' \
    independent.mkv.json > /dev/null

# Keep compressed payloads, decode order, priming and final padding across the remux.
jq -es '
    def audio: [.packets[] | select(.codec_type=="audio")];
    def video: [.packets[] | select(.codec_type=="video")];
    def hashes: [video[].data_hash, audio[].data_hash];
    (.[0]|hashes)==(.[1]|hashes) and all(.[];
        [.streams[].codec_name]==["h264","aac"] and .streams[0].has_b_frames>0 and
        ([video[].pts] | length==24 and .!=sort) and
        (audio | length==48 and [.[0].side_data_list[].skip_samples]==[1024] and
        [.[-1].side_data_list[].discard_padding]==[128]) and all(hashes[]; .!=null))
' original.mp4.json copied.mkv.json > /dev/null
/usr/bin/cmp original.mp4.yuv copied.mkv.yuv
/usr/bin/cmp original.mp4.pcm copied.mkv.pcm
/usr/bin/cmp original.mp4.ref.pcm copied.mkv.ref.pcm
test "$(stat -f %z copied.mkv.yuv)" -eq 552960
test "$(stat -f %z copied.mkv.pcm)" -eq 192000
test "$(stat -f %z copied.mkv.ref.pcm)" -eq 192000

# As in decode.sh, compare all decoded PCM16 values without time or gain correction.
ffmpeg -v error -xerror -f s16le -ar 48000 -ac 2 -i copied.mkv.ref.pcm \
    -f s16le -ar 48000 -ac 2 -i copied.mkv.pcm \
    -filter_complex '[1:a]volume=-1[inv];[0:a][inv]amix=inputs=2:normalize=0,aformat=sample_fmts=s16,astats=metadata=1:reset=0:measure_perchannel=none:measure_overall=Max_level+Min_level+Number_of_samples,ametadata=mode=print:file=audio.delta' \
    -f null -
jq -Rne '
    [inputs | select(startswith("lavfi.astats.Overall.")) | split("=") |
        {key:(.[0]|split(".")|last),value:(.[1]|tonumber)}] | from_entries |
    if .Number_of_samples==48000 and (.Min_level|fabs)<=1 and (.Max_level|fabs)<=1
    then . else error("unexpected AAC sample count or error: \(.)") end
' audio.delta > audio.delta.json

# Corrupt a late packet only. A decoder may have written earlier pictures or audio blocks.
for kind in v a; do
    index=16
    if [[ $kind == a ]]; then index=7; fi
    ffmpeg -v error -i independent.mkv -map 0 -c copy "-bsf:$kind" "noise=amount='if(eq(n,$index),1,0)'" "damaged-$kind.mkv"
    inspect "damaged-$kind.mkv"
    jq -es --arg kind "$kind" --argjson index "$index" '
        def hashes: [.packets[] | select(.codec_type[:1]==$kind) | .data_hash];
        (.[0]|hashes) as $a | (.[1]|hashes) as $b |
        ($a|length)==($b|length) and [range(0;$a|length) | select($a[.]!=$b[.])]==[$index]
    ' independent.mkv.json "damaged-$kind.mkv.json" > /dev/null
done
ffmpeg -v error -i independent.mkv -map 0 -c:v mpeg4 -c:a pcm_s16le unsupported.mkv
ffmpeg -v error -i independent.mkv -map 0:v -map 0:v -map 0:a -map 0:a -c copy multiple.mkv
head -c 64 independent.mkv > short.mkv
mkdir refused
printf 'keep' > refused/existing.yuv
printf 'keep' > refused/existing.pcm
refuse() {
    local status=0
    PATH=/nonexistent "$tool" -i "$1" "$2" -f "$3" "refused/$4" 2> "$1.$3.error" || status=$?
    if [[ $status != 1 && $status != 2 ]]; then echo "Unexpected exit $status for $1 to $3"; exit 1; fi
    grep -Fq 'bffmpeg:' "$1.$3.error"
    test "$(find refused -mindepth 1 -maxdepth 1 | wc -l)" -eq 2
}
refuse native.mkv -an rawvideo existing.yuv
refuse native.mkv -vn s16le existing.pcm
refuse damaged-v.mkv -an rawvideo bad.yuv
refuse damaged-a.mkv -vn s16le bad.pcm
grep -Fq 'FFV1 frame 16:' damaged-v.mkv.rawvideo.error
grep -Fq 'FLAC packet 7:' damaged-a.mkv.s16le.error
for bad in multiple.mkv unsupported.mkv short.mkv; do
    refuse "$bad" -an rawvideo bad.yuv
    refuse "$bad" -vn s16le bad.pcm
done
test "$(cat refused/existing.yuv)" = keep
test "$(cat refused/existing.pcm)" = keep
echo 'PASS Matroska FFV1/FLAC round trips, reordered AVC, trimmed AAC, 10 refusals and cleanup'
