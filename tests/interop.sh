#!/bin/sh
# External references generate fixtures and decode outputs. No product algorithm lives here.
set -eu
root="$(cd "$(dirname "$0")/.." && pwd)"
base="${BFFMPEG_TEST_ROOT:-${TMPDIR:-/tmp}}"
mkdir -p "$base"
work="$(mktemp -d "$base/interop.XXXXXX")"
echo "Evidence in $work"
cd "$work"
encode="$root/build/bffmpeg"
probe="$root/build/bffprobe"
ffmpeg -v error -f lavfi -i testsrc2=s=640x360:r=25 -frames:v 25 -pix_fmt yuv420p -f rawvideo frames.yuv
ffmpeg -v error -f lavfi -i 'anoisesrc=r=48000:d=1:a=0.001:seed=17' -ac 2 -f s16le stereo.pcm
PATH=/nonexistent "$encode" -s 640x360 -r 25 -i frames.yuv -i stereo.pcm result.mkv
PATH=/nonexistent "$probe" result.mkv > result.json
jq -e '.format_name=="matroska" and [.streams[].codec_id]==["V_FFV1","A_FLAC"] and [.streams[].packets]==[25,12] and .streams[1].sample_rate==48000' result.json
ffmpeg -v error -xerror -i result.mkv -map 0:v -fps_mode passthrough -pix_fmt yuv420p -f rawvideo output.yuv -map 0:a -f s16le output.pcm
cmp frames.yuv output.yuv
cmp stereo.pcm output.pcm
ffprobe -v error -show_entries packet=stream_index,pts -of csv=p=0 result.mkv > pts.csv
cmp "$root/tests/pts.csv" pts.csv
"$encode" -s 640x360 -r 30000/1001 -i frames.yuv video.mkv
test "$(ffprobe -v error -show_entries stream=avg_frame_rate -of csv=p=0 video.mkv)" = '30000/1001'
ffmpeg -v error -xerror -i video.mkv -fps_mode passthrough -f rawvideo video.yuv
cmp frames.yuv video.yuv
ffmpeg -v error -f lavfi -i testsrc2=s=64x48:r=2 -frames:v 70 -pix_fmt yuv420p -f rawvideo long.yuv
"$encode" -s 64x48 -r 2 -i long.yuv -i stereo.pcm long.mkv
ffmpeg -v error -xerror -i long.mkv -map 0:v -fps_mode passthrough -f rawvideo long-back.yuv -map 0:a -f s16le short-back.pcm
cmp long.yuv long-back.yuv
cmp stereo.pcm short-back.pcm
test "$(ffprobe -v error -show_entries format=duration -of csv=p=0 long.mkv)" = 35.000000
"$encode" -i stereo.pcm audio.flac
"$encode" -i audio.flac again.pcm
cmp stereo.pcm again.pcm
ffmpeg -v error -xerror -i audio.flac -f s16le external.pcm
cmp stereo.pcm external.pcm
ffmpeg -v error -f s16le -ar 48000 -ac 2 -i stereo.pcm reference.flac
"$encode" -i reference.flac independent.pcm
cmp stereo.pcm independent.pcm
"$probe" audio.flac > audio.json
jq -e '.codec_name=="flac" and .samples_per_channel==48000 and .channels==2' audio.json
for ext in mp4 mov webm; do
    codec=mpeg4
    if test "$ext" = webm; then codec=libvpx; fi
    ffmpeg -v error -f lavfi -i testsrc2=s=160x96:r=24 -frames:v 8 -c:v "$codec" "clip.$ext"
    "$probe" "clip.$ext" > "$ext.json"
    jq -e --arg ext "$ext" '.format_name==$ext and .streams[0].packets==8 and .streams[0].width==160 and .streams[0].height==96' "$ext.json"
done
printf 'preserve' > keep.mkv
printf 'preserve' > keep.flac
printf 'x' > partial.pcm
printf 'x' > partial.yuv
refuse() {
    status=0
    "$@" 2>>refusals.log || status=$?
    test "$status" = 1 || test "$status" = 2 || { echo "Unexpected exit $status from $*"; exit 1; }
}
refuse "$encode" -s 640x360 -r 25 -i frames.yuv keep.mkv
refuse "$encode" -i stereo.pcm keep.flac
refuse "$encode" -s 640x360 -r 0 -i frames.yuv bad.mkv
refuse "$encode" -s 640x360 -r 25/0 -i frames.yuv bad.mkv
refuse "$encode" -s 641x360 -r 25 -i frames.yuv bad.mkv
refuse "$encode" -s 640x360 -r 25 -i partial.yuv bad.mkv
refuse "$encode" -s 640x360 -r 25 -i frames.yuv -i partial.pcm bad.mkv
refuse "$encode" -i partial.pcm bad.flac
refuse "$probe" keep.flac
refuse "$probe" keep.mkv
refuse "$encode" -s 640x360 -r 25 -i missing.yuv bad.mkv
refuse "$encode" -s 640x360 -r 25 -i frames.yuv -i stereo.pcm wrong.mp4
test ! -e wrong.mp4
test "$(cat keep.mkv)" = preserve
test "$(cat keep.flac)" = preserve
test ! -e bad.mkv
test ! -e bad.flac
otool -L "$encode" "$probe" > linkage.txt
cat linkage.txt
if grep -Ei 'libav(codec|format|util|filter)|libsw(scale|resample)|lib(x26[45]|vpx|opus|dav1d)' linkage.txt; then exit 1; fi
echo 'PASS byte comparisons, 37 packet timestamps, container probes, refusal cases and linkage'
