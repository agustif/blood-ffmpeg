#!/bin/bash
# Compare complete presentations across input codecs, timing changes and scale paths.
set -euo pipefail
export LC_ALL=C
root="$(cd "$(dirname "$0")/.." && pwd)"
base="${BFFMPEG_TEST_ROOT:-${TMPDIR:-/tmp}}"
mkdir -p "$base"
work="$(mktemp -d "$base/transcode.XXXXXX")"
echo "Transcode evidence in $work"
cd "$work"
tool="$root/build/bffmpeg"

# Changing hue makes a one-frame shift visible even when the scene moves slowly.
# Keep contrast and saturation moderate to limit clipping in the RGB round trip.
for size in 160x96 320x192; do
    ffmpeg -v error -f lavfi -i "testsrc2=s=$size:r=24:d=1" -f lavfi -i 'anoisesrc=r=48000:d=1:a=0.01:seed=17' \
        -map 0:v -map 1:a -vf 'eq=contrast=0.6,hue=h=137*n:s=0.45' -c:v libx264 -threads:v 1 -preset medium \
        -profile:v baseline -pix_fmt yuv420p -g 12 -bf 0 -x264-params scenecut=0 -c:a aac -ac 2 "$size.mp4"
    # Both decoders should see the exact same input pixels.
    ffmpeg -v error -xerror -i "$size.mp4" -map 0:v:0 -map 0:a:0 -c:v ffv1 -level 3 -coder range_def \
        -context 0 -g 6 -slices 4 -slicecrc 1 -c:a flac -sample_fmt s16 "$size.mkv"
done
ffmpeg -v error -i 320x192.mp4 -map 0:v -map 0:a -c:a copy -c:v libx264 -threads:v 1 \
    -preset medium -profile:v high -g 12 -bf 2 -x264-params b-adapt=0:scenecut=0 reordered.mp4

for src in 160x96.mp4 160x96.mkv 320x192.mp4 320x192.mkv reordered.mp4; do
    ffprobe -v error -show_streams -show_packets -of json "$src" > "$src.input.json"
    jq -e --arg src "$src" '
        .streams[0] as $v | [.packets[] | select(.codec_type=="video") | .pts] as $pts |
        .streams[1].codec_type=="audio" and $v.avg_frame_rate=="24/1" and ($pts|unique|length)==24 and
        (if $src=="reordered.mp4" then $v.profile=="High" and $v.has_b_frames>0 and $pts!=($pts|sort)
         elif ($src|endswith(".mp4")) then $v.profile=="Constrained Baseline"
         else $v.codec_name=="ffv1" end)
    ' "$src.input.json" > /dev/null
    out="$src.scaled.mkv"
    PATH=/nonexistent "$tool" -i "$src" -an -vf scale=160:96 -r 25 -c:v ffv1 "$out"
    # The requested rate retimes 24 pictures to 960 ms. It must not synthesize frame 25.
    ffprobe -v error -show_streams -show_packets -show_format -of json "$out" > "$src.output.json"
    jq -e '
        (.streams|length)==1 and .streams[0].codec_name=="ffv1" and
        .streams[0].width==160 and .streams[0].height==96 and .streams[0].pix_fmt=="yuv420p" and
        .streams[0].avg_frame_rate=="25/1" and .streams[0].time_base=="1/1000" and
        [.packets[].pts]==[range(0;960;40)] and (.format.duration|tonumber)==0.96
    ' "$src.output.json" > /dev/null
    ffmpeg -v error -xerror -i "$out" -map 0:v:0 -fps_mode passthrough -pix_fmt yuv420p -f rawvideo "$out.ref.yuv"
    PATH=/nonexistent "$tool" -i "$out" -an -f rawvideo "$out.yuv"
    test "$(stat -f %z "$out.yuv")" -eq 552960
    /usr/bin/cmp "$out.ref.yuv" "$out.yuv"
    ffprobe -v error -f rawvideo -video_size 160x96 -pixel_format yuv420p -show_data_hash sha256 \
        -show_entries packet=data_hash -of json "$out.yuv" > "$src.hashes.json"
    jq -e '[.packets[].data_hash] | length==24 and all(.[]; .!=null) and (unique|length)==24' "$src.hashes.json" > /dev/null

    if [[ $src == 160x96.* ]]; then
        ffmpeg -v error -xerror -i "$src" -map 0:v:0 -fps_mode passthrough -pix_fmt yuv420p -f rawvideo "$src.source.yuv"
        /usr/bin/cmp "$src.source.yuv" "$out.yuv"
    else
        # Compare by frame ordinal at the same raw playback rate. FFmpeg scales YUV
        # directly while the Blood image package filters RGBA, so allow numeric differences.
        ffmpeg -v error -xerror -i "$src" -map 0:v:0 -fps_mode passthrough \
            -vf 'scale=160:96:in_color_matrix=bt601:out_color_matrix=bt601:in_range=tv:out_range=tv:flags=lanczos,format=yuv420p' \
            -f rawvideo "$src.lanczos.yuv"
        test "$(stat -f %z "$src.lanczos.yuv")" -eq 552960
        ffmpeg -v error -xerror -f rawvideo -video_size 160x96 -pix_fmt yuv420p -framerate 25 -i "$out.yuv" \
            -f rawvideo -video_size 160x96 -pix_fmt yuv420p -framerate 25 -i "$src.lanczos.yuv" \
            -filter_complex "psnr=stats_file=$src.psnr:shortest=1:repeatlast=0" -f null -
        # A one-frame shift measured below 18 dB on the control. Require 30 dB on every picture.
        jq -Rne '
            [inputs | capture("psnr_avg:(?<db>[0-9.]+|inf) ").db] |
            if length!=24 or any(.[]; .!="inf" and (tonumber<30)) then error("scale or presentation mismatch: \(.)")
            else . end
        ' "$src.psnr" > "$src.psnr.json"
    fi
done
for size in 160x96 320x192; do
    /usr/bin/cmp "$size.mp4.scaled.mkv.yuv" "$size.mkv.scaled.mkv.yuv"
done

ffmpeg -v error -i 160x96.mp4 -an -frames:v 2 -c:v mpeg4 unsupported.mp4
mkdir refused
printf 'keep' > refused/existing.mkv
refuse() {
    local status=0
    PATH=/nonexistent "$tool" -i "$1" -an -vf "scale=$2" -r "$3" -c:v ffv1 "refused/$4" 2>>refusals.log || status=$?
    if [[ $status != 1 && $status != 2 ]]; then echo "Unexpected exit $status for $1 at $2 and $3 fps"; exit 1; fi
    test "$(find refused -mindepth 1 -maxdepth 1)" = refused/existing.mkv
    test "$(cat refused/existing.mkv)" = keep
}
refuse 160x96.mp4 160:96 25 existing.mkv
refuse 160x96.mp4 159:96 25 bad.mkv
refuse 160x96.mkv 160:95 25 bad.mkv
refuse 320x192.mkv 160:96 0 bad.mkv
refuse unsupported.mp4 160:96 25 bad.mkv
echo 'PASS 120 FFV1 frames, identity pixels, per-frame Lanczos comparison, exact retiming, 5 refusals and cleanup'
