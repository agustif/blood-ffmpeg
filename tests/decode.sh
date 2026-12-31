#!/bin/bash
# FFmpeg provides independent coded fixtures and raw references. Isolate bffmpeg from PATH.
set -euo pipefail
export LC_ALL=C
root="$(cd "$(dirname "$0")/.." && pwd)"
base="${BFFMPEG_TEST_ROOT:-${TMPDIR:-/tmp}}"
mkdir -p "$base"
work="$(mktemp -d "$base/interop.XXXXXX")"
echo "Decode evidence in $work"
cd "$work"
decoder="$root/build/bffmpeg"

for profile in baseline main high; do
    bf=2
    if [[ $profile == baseline ]]; then bf=0; fi
    ffmpeg -v error -f lavfi -i testsrc2=s=160x96:r=25 -frames:v 24 -threads:v 1 \
        -c:v libx264 -preset medium -profile:v "$profile" -pix_fmt yuv420p -g 12 \
        -bf "$bf" -x264-params b-adapt=0:scenecut=0:slices=2 "$profile.mp4"
done
# Different deterministic noise on the left and right makes a channel swap visible.
ffmpeg -v error -f lavfi -i 'anoisesrc=r=48000:d=1:a=0.1:seed=17' \
    -f lavfi -i 'anoisesrc=r=48000:d=1:a=0.07:seed=19' -filter_complex '[0][1]amerge=inputs=2' \
    -c:a aac -profile:a aac_low -b:a 160k stereo.m4a
ffmpeg -v error -f lavfi -i 'anoisesrc=r=44100:d=0.4:a=0.1:seed=29' -c:a aac -profile:a aac_low -b:a 64k mono.m4a
ffmpeg -v error -i high.mp4 -i stereo.m4a -map 1:a -map 0:v -c copy audio-first.mp4
ffmpeg -v error -i main.mp4 -i mono.m4a -map 0:v -map 1:a -c copy video-first.mp4

check_video() {
    local src=$1 profile=$2 index=$3
    ffprobe -v error -select_streams v:0 -show_packets -show_streams -of json "$src" > "$src.video.json"
    jq -e --arg profile "$profile" --argjson index "$index" '
        .streams[0] as $track | [.packets[].pts] as $pts |
        $track.index==$index and $track.codec_name=="h264" and $track.profile==$profile and
        $track.pix_fmt=="yuv420p" and $track.width==160 and $track.height==96 and
        ($pts|length)==24 and ($pts|unique|length)==24 and
        (if $profile=="Constrained Baseline" then $track.has_b_frames==0 and $pts==($pts|sort)
         else $track.has_b_frames>0 and $pts!=($pts|sort) end)
    ' "$src.video.json" > /dev/null
    ffmpeg -v error -xerror -i "$src" -map 0:v:0 -fps_mode passthrough -pix_fmt yuv420p -f rawvideo "$src.reference.yuv"
    PATH=/nonexistent "$decoder" -i "$src" -an -f rawvideo "$src.yuv"
    test "$(stat -f %z "$src.reference.yuv")" -eq 552960
    /usr/bin/cmp "$src.reference.yuv" "$src.yuv"
}

check_audio() {
    local src=$1 rate=$2 channels=$3 count=$4 padding=$5 index=$6
    ffprobe -v error -select_streams a:0 -show_packets -show_streams -of json "$src" > "$src.audio.json"
    jq -e --arg rate "$rate" --argjson channels "$channels" --argjson count "$count" \
        --argjson padding "$padding" --argjson index "$index" '
        .streams[0] as $track |
        $track.index==$index and $track.codec_name=="aac" and $track.profile=="LC" and
        $track.sample_rate==$rate and $track.channels==$channels and $track.duration_ts==$count and
        .packets[0].pts == -1024 and [.packets[0].side_data_list[].skip_samples]==[1024] and
        [.packets[-1].side_data_list[].discard_padding]==[$padding]
    ' "$src.audio.json" > /dev/null
    ffmpeg -v error -xerror -i "$src" -map 0:a:0 -f s16le "$src.reference.pcm"
    PATH=/nonexistent "$decoder" -i "$src" -vn -f s16le "$src.pcm"
    test "$(stat -f %z "$src.reference.pcm")" -eq "$((count * channels * 2))"
    test "$(stat -f %z "$src.pcm")" -eq "$((count * channels * 2))"
    # Subtract at unity gain without resampling or time correction. astats reports
    # cumulative extrema across both channels in integer PCM units after conversion.
    ffmpeg -v error -xerror -f s16le -ar "$rate" -ac "$channels" -i "$src.reference.pcm" \
        -f s16le -ar "$rate" -ac "$channels" -i "$src.pcm" \
        -filter_complex "[1:a]volume=-1[inv];[0:a][inv]amix=inputs=2:normalize=0,aformat=sample_fmts=s16,astats=metadata=1:reset=0:measure_perchannel=none:measure_overall=Max_level+Min_level+Number_of_samples,ametadata=mode=print:file=$src.delta" \
        -f null -
    jq -Rne --argjson count "$count" '
        [inputs | select(startswith("lavfi.astats.Overall.")) | split("=") |
            {key:(.[0]|split(".")|last),value:(.[1]|tonumber)}] | from_entries |
        if .Number_of_samples==$count and (.Min_level|fabs)<=1 and (.Max_level|fabs)<=1
        then . else error("AAC length or peak delta outside tolerance: \(.)") end
    ' "$src.delta" > "$src.delta.json"
}
check_video baseline.mp4 'Constrained Baseline' 0
check_video main.mp4 Main 0
check_video high.mp4 High 0
check_video audio-first.mp4 High 1
check_video video-first.mp4 Main 0
check_audio stereo.m4a 48000 2 48000 128 0
check_audio mono.m4a 44100 1 17640 792 0
check_audio audio-first.mp4 48000 2 48000 128 0
check_audio video-first.mp4 44100 1 17640 792 1

ffmpeg -v error -i baseline.mp4 -frames:v 2 -c:v mpeg4 other.mp4
ffmpeg -v error -i mono.m4a -c:a alac other.m4a
ffmpeg -v error -f lavfi -i anullsrc=r=48000:cl=5.1:d=0.1 -c:a aac -profile:a aac_low surround.m4a
ffmpeg -v error -display_rotation 90 -i baseline.mp4 -c copy rotated.mp4
ffmpeg -v error -i baseline.mp4 -c:v copy -tag:v avc3 variant.mp4
ffmpeg -v error -i baseline.mp4 -frames:v 2 -threads:v 1 -c:v libx264 -pix_fmt yuv444p yuv444.mp4
ffmpeg -v error -i main.mp4 -map 0:v -map 0:v -disposition:v:0 default -disposition:v:1 default -c copy multiple.mp4
ffmpeg -v error -i mono.m4a -map 0:a -map 0:a -disposition:a:0 default -disposition:a:1 default -c copy multiple.m4a
head -c 64 main.mp4 > short.mp4
mkdir refused
printf 'keep' > refused/existing.yuv
printf 'keep' > refused/existing.pcm
refuse() {
    local status=0
    PATH=/nonexistent "$decoder" -i "$1" "$2" -f "$3" "refused/$4" 2> "$1.$3.error" || status=$?
    if [[ $status != 1 && $status != 2 ]]; then echo "Unexpected exit $status for $1 to $3"; exit 1; fi
    grep -Fq 'bffmpeg:' "$1.$3.error"
    test "$(find refused -mindepth 1 -maxdepth 1 | wc -l)" -eq 2
}
refuse baseline.mp4 -an rawvideo existing.yuv
refuse stereo.m4a -vn s16le existing.pcm
test "$(cat refused/existing.yuv)" = keep
test "$(cat refused/existing.pcm)" = keep
for bad in other.mp4 rotated.mp4 variant.mp4 yuv444.mp4 multiple.mp4 mono.m4a short.mp4; do
    refuse "$bad" -an rawvideo bad.yuv
done
for bad in other.m4a surround.m4a multiple.m4a high.mp4 short.mp4; do
    refuse "$bad" -vn s16le bad.pcm
done
echo 'PASS 120 AVC frames in presentation order, AAC-LC alignment and peak error <= 1, both track orders and 14 refusals'
