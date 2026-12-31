#!/bin/bash
# Replay three synthetic upstream recipes, then exercise the Blood clients on those files.
# FFmpeg 74e4393595cf2b5857f0da925c4e0dd74ea306e5. See README.md.
set -euo pipefail
export LC_ALL=C
root="$(cd "$(dirname "$0")/.." && pwd)"
base="${BFFMPEG_TEST_ROOT:-${TMPDIR:-/tmp}}"
mkdir -p "$base"
work="$(mktemp -d "$base/replay.XXXXXX")"
echo "FATE replay evidence in $work"
cd "$work"
probe="$root/build/bffprobe"
encode="$root/build/bffmpeg"

for tool in ffmpeg ffprobe; do
    "$tool" -version > "$tool.version"
    if ! grep -q "^$tool version 9\.1 " "$tool.version"; then
        echo "This replay requires the FFmpeg 9.1 reference build. See README.md." >&2
        exit 1
    fi
done
# tests/fate-run.sh:194–203 and 233–238. The two oneline references are container MD5s.
ref=(ffmpeg -v error -nostdin -nostats -noauto_conversion_filters -cpuflags all -y)
dec=(-hwaccel none -threads 1 -thread_type frame+slice)
"${ref[@]}" -filter_complex 'testsrc=size=2x2:duration=1,setpts=N*N:strip_fps=1' \
    -c rawvideo -fflags +bitexact -f mov vfr.mov
"${ref[@]}" -f lavfi "${dec[@]}" -i color=blue,format=rgb24,trim=duration=0.04 \
    -f lavfi "${dec[@]}" -i anullsrc,aformat=s16,atrim=duration=2 \
    -c:v png -c:a pcm_s16le -movflags +empty_moov+hybrid_fragmented \
    -frag_duration 1000000 -frag_interleave 1 -bitexact -f mp4 flush.mp4
# tests/fate/mov.mak:124–126 and 394–396.
md5 -q vfr.mov > vfr.md5
md5 -q flush.mp4 > flush.md5
test "$(cat vfr.md5)" = 1558b4a9398d8635783c93f84eb5a60d
test "$(cat flush.md5)" = 46f748faa3b8b59ebeeb789bee75008a

# tests/fate/mov.mak:488–499. Check the exact compact packet report against the upstream reference digest.
ffmpeg -nostdin -v error -filter_complex 'color=c=black:s=2x2:r=1,setpts=N+N*N' \
    -frames:v 3 -fps_mode vfr -c:v mpeg4 -bf 2 -q:v 2 -threads 1 \
    -flags +bitexact -fflags +bitexact -f mov bframe.mov -y
ffprobe -show_packets -show_entries packet=pts,dts,duration -print_format compact \
    -select_streams v -v 0 bframe.mov > packets.txt
printf '%s  packets.txt\n' 574e1c343065bc4f6d41030134e46b5318836170281aaaf07bf5e6c0a4da34d9 | shasum -a 256 -c -
echo 'PASS upstream FATE replay of mov-vfr, mov-mp4-frag-flush and mov-vfr-bframes-derived-duration'

# bffprobe reports the stored index, so compare with ffprobe before edit-list selection.
for file in vfr.mov bframe.mov flush.mp4; do
    ffprobe -v error -ignore_editlist 1 -count_packets \
        -show_entries stream=codec_tag_string,width,height,nb_read_packets,time_base,channels,sample_rate \
        -of json "$file" > "$file.reference.json"
    PATH=/nonexistent "$probe" "$file" > "$file.blood.json"
    jq -e --arg format "${file##*.}" --slurpfile ref "$file.reference.json" '
        .format_name == $format and (.streams | length) > 0 and
        ([.streams[] | [.codec_id, .width, .height, .packets, .channels, .sample_rate, .ticks_per_second]] ==
         [$ref[0].streams[] | [.codec_tag_string, (.width // 0), (.height // 0), (.nb_read_packets | tonumber),
             (.channels // 0), (.sample_rate // "0" | tonumber), (.time_base | split("/") | .[1] | tonumber)]])
    ' "$file.blood.json" >/dev/null
done
ffprobe -v error -count_packets -show_entries stream=nb_frames,nb_read_packets -of json vfr.mov > vfr.edited.json
jq -e '.streams[0].nb_frames=="25" and .streams[0].nb_read_packets=="24"' vfr.edited.json >/dev/null
jq -e '.streams[0].packets==25' vfr.mov.blood.json >/dev/null

# MPEG-4 Part 2 is outside the AVC copy profile. An unsupported copy must leave no output.
status=0
PATH=/nonexistent "$encode" -i bframe.mov -c copy rejected.mkv 2> rejection.log || status=$?
test "$status" = 2
test ! -e rejected.mkv

# A separate local comparison uses the blue frame and silence normalized to our raw input profile.
ffmpeg -v error -xerror -i flush.mp4 -map 0:v -pix_fmt yuv420p -f rawvideo blue.yuv \
    -map 0:a -ar 48000 -f s16le silence.pcm
test "$(stat -f %z blue.yuv)" = 115200
test "$(stat -f %z silence.pcm)" = 384000
PATH=/nonexistent "$encode" -s 320x240 -r 25 -i blue.yuv -i silence.pcm replay.mkv
PATH=/nonexistent "$probe" replay.mkv > replay.json
jq -e '[.streams[].codec_id]==["V_FFV1","A_FLAC"] and [.streams[].packets]==[1,24]' replay.json >/dev/null
ffmpeg -v error -xerror -i replay.mkv -map 0:v -fps_mode passthrough -pix_fmt yuv420p -f rawvideo check.yuv \
    -map 0:a -f s16le check.pcm
cmp blue.yuv check.yuv
cmp silence.pcm check.pcm
echo 'PASS Blood sample indexes, unsupported copy refusal and normalized FFV1/FLAC byte comparisons'
