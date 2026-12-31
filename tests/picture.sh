#!/bin/sh
# FFmpeg creates independent fixtures and compares decoded pixels. Product CLIs run without PATH.
set -eu
export LC_ALL=C
root="$(cd "$(dirname "$0")/.." && pwd)"
base="${BFFMPEG_TEST_ROOT:-${TMPDIR:-/tmp}}"
mkdir -p "$base"
work="$(mktemp -d "$base/interop.XXXXXX")"
echo "Picture evidence in $work"
cd "$work"
encode="$root/build/bffmpeg"
probe="$root/build/bffprobe"

# The first pixels have zero alpha and nonzero RGB. Losing hidden colors must fail.
ffmpeg -v error -f lavfi -i 'gradients=s=93x63:c0=0xFF3412@0:c1=0x00FFAA@1:x0=15:y0=12:x1=92:y1=62:speed=0:seed=17' \
    -frames:v 1 -pix_fmt rgba alpha.png
PATH=/nonexistent "$encode" -i alpha.png identity.png
for file in alpha.png identity.png; do
    ffmpeg -v error -xerror -i "$file" -pix_fmt rgba -f rawvideo "$file.rgba"
done
test "$(wc -c < alpha.png.rgba)" -eq 23436
cmp alpha.png.rgba identity.png.rgba

check_picture() {
    PATH=/nonexistent "$probe" "$1" > "$1.json"
    ffprobe -v error -show_entries stream=codec_name,width,height -of json "$1" > "$1.ref.json"
    jq -e --slurpfile ref "$1.ref.json" --arg codec "$2" --argjson w "$3" --argjson h "$4" --argjson channels "$5" '
        {codec_name,width,height} == $ref[0].streams[0] and
        .codec_name==$codec and .width==$w and .height==$h and
        .channels==$channels and .has_alpha==($channels==4)
    ' "$1.json" > /dev/null
}
check_picture identity.png png 93 63 4

# Compare the lossy path on a smooth RGB gradient. Measure in full-range planar RGB.
check_psnr() {
    ffmpeg -v error -xerror -i "$1" -i "$2" -filter_complex \
        "[0:v]format=gbrp[ref];[1:v]format=gbrp[actual];[ref][actual]psnr=stats_file=$2.psnr" -f null -
    jq -Rne --argjson threshold "$3" '
        [inputs | capture("psnr_avg:(?<value>[^ ]+)").value |
            if .=="inf" then true else tonumber >= $threshold end] == [true]
    ' "$2.psnr" > /dev/null || { cat "$2.psnr" >&2; exit 1; }
}
ffmpeg -v error -f lavfi -i 'gradients=s=112x64:c0=0x2840A0:c1=0xB07033:x0=0:y0=0:x1=111:y1=63:speed=0:seed=17' \
    -frames:v 1 -pix_fmt rgb24 gradient.png
ffmpeg -v error -i gradient.png -vf scale=173:99:flags=lanczos -frames:v 1 -pix_fmt rgb24 target.png
PATH=/nonexistent "$encode" -i gradient.png -vf scale=173:99 scaled.jpg
check_picture scaled.jpg mjpeg 173 99 3
check_psnr target.png scaled.jpg 40
ffmpeg -v error -i gradient.png -q:v 3 -pix_fmt yuvj444p reference.jpg
PATH=/nonexistent "$encode" -i reference.jpg decoded.png
check_picture decoded.png png 112 64 3
check_psnr reference.jpg decoded.png 48

# Primary colors expose swapped planes or frames. Verify both numbering conventions.
i=0
for color in 0xFF0000 0x00FF00 0x0000FF; do
    ffmpeg -v error -f lavfi -i "color=c=${color}:s=80x48,format=rgba" -frames:v 1 -pix_fmt rgb24 "frame00$i.png"
    ln "frame00$i.png" "start$((i + 1)).png"
    i=$((i + 1))
done
PATH=/nonexistent "$encode" -i frame000.png -vf scale=160:96 red.png
check_picture red.png png 160 96 3
ffmpeg -v error -f lavfi -i 'color=c=0xFF0000:s=160x96,format=rgba' -frames:v 1 -pix_fmt rgb24 -f rawvideo reference.rgb
ffmpeg -v error -xerror -i red.png -pix_fmt rgb24 -f rawvideo red.rgb
cmp reference.rgb red.rgb

check_sequence() {
    ffprobe -v error -show_streams -show_packets -of json "$1" > "$1.json"
    jq -e --argjson w "$2" --argjson h "$3" '
        (.streams|length)==1 and .streams[0].codec_name=="ffv1" and .streams[0].pix_fmt=="yuv420p" and
        .streams[0].width==$w and .streams[0].height==$h and .streams[0].avg_frame_rate=="25/1" and
        .streams[0].time_base=="1/1000" and [.packets[].pts]==[0,40,80]
    ' "$1.json" > /dev/null
    ffmpeg -v error -framerate 25 -i 'frame%03d.png' \
        -vf "scale=$2:$3:in_range=full:out_range=tv:out_color_matrix=bt601:flags=area+accurate_rnd+bitexact,format=yuv420p" \
        -f rawvideo "$1.ref.yuv"
    ffmpeg -v error -xerror -i "$1" -map 0:v:0 -fps_mode passthrough -pix_fmt yuv420p -f rawvideo "$1.yuv"
    cmp "$1.ref.yuv" "$1.yuv"
}
PATH=/nonexistent "$encode" -framerate 25 -i 'start%d.png' original.mkv
check_sequence original.mkv 80 48
PATH=/nonexistent "$encode" -framerate 25 -i 'frame%03d.png' -vf scale=160:96 scaled.mkv
check_sequence scaled.mkv 160 96

refuse() {
    status=0
    PATH=/nonexistent "$@" >> refusals.stdout 2>> refusals.log || status=$?
    test "$status" = 1 || test "$status" = 2 || { echo "Unexpected exit $status from $*" >&2; exit 1; }
    test ! -e bad.png
    test ! -e bad.mkv
}
ln frame000.png gap000.png
ln frame002.png gap002.png
ln frame000.png mixed000.png
ln red.png mixed001.png
ln frame000.png damaged000.png
head -c 12 frame001.png > damaged001.png
printf 'keep' > existing.png
refuse "$encode" -i alpha.png existing.png
test "$(cat existing.png)" = keep
refuse "$encode" -i damaged001.png bad.png
refuse "$probe" damaged001.png
refuse "$encode" -i alpha.png -vf scale=0:96 bad.png
refuse "$encode" -i alpha.png -vf scale=16385:16 bad.png
refuse "$encode" -framerate 25 -i 'gap%03d.png' bad.mkv
refuse "$encode" -framerate 25 -i 'frame%d%d.png' bad.mkv
refuse "$encode" -framerate 25 -i 'frame%03d.png' -vf scale=159:96 bad.mkv
refuse "$encode" -framerate 25 -i 'mixed%03d.png' -vf scale=160:96 bad.mkv
refuse "$encode" -framerate 25 -i 'damaged%03d.png' bad.mkv
test ! -s refusals.stdout
echo 'PASS PNG identity, scaling, JPEG quality, probes, numbered FFV1 frame bytes and timestamps, malformed inputs and gaps'
