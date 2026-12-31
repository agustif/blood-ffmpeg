#!/bin/sh
# FFmpeg creates independent fixtures and decodes each side. The product runs without PATH.
set -eu
root="$(cd "$(dirname "$0")/.." && pwd)"
base="${BFFMPEG_TEST_ROOT:-${TMPDIR:-/tmp}}"
mkdir -p "$base"
work="$(mktemp -d "$base/remux.XXXXXX")"
echo "Remux evidence in $work"
cd "$work"
encode="$root/build/bffmpeg"

ffmpeg -v error -f lavfi -i testsrc2=s=160x96:r=25 -frames:v 12 \
    -c:v libx264 -threads:v 1 -preset ultrafast -bf 0 -g 6 -pix_fmt yuv420p video.mp4
ffmpeg -v error -f lavfi -i testsrc2=s=160x96:r=30000/1001:d=1 \
    -f lavfi -i 'anoisesrc=r=48000:d=1:a=0.1:seed=17' -map 0:v -map 1:a \
    -c:v libx264 -threads:v 1 -preset veryfast -bf 2 -g 12 -x264-params b-adapt=0:scenecut=0 \
    -c:a aac -ac 2 -ar 48000 -b:a 96k av.mp4
ffmpeg -v error -i video.mp4 -f lavfi -i 'anoisesrc=r=44100:d=0.4:a=0.1:seed=29' \
    -map 1:a -map 0:v -c:v copy -c:a aac -ac 1 -ar 44100 -b:a 64k mono.mp4

for clip in video av mono; do
    PATH=/nonexistent "$encode" -i "$clip.mp4" -c copy "$clip.mkv"
    for file in "$clip.mp4" "$clip.mkv"; do
        ffprobe -v error -show_data_hash sha256 -show_packets -show_streams -show_format -of json "$file" > "$file.json"
        ffmpeg -v error -xerror -i "$file" -map 0:v:0 -fps_mode passthrough -pix_fmt yuv420p -f rawvideo "$file.yuv"
        if test "$clip" != video; then
            ffmpeg -v error -xerror -i "$file" -map 0:a:0 -f s16le "$file.pcm"
        fi
    done
    # Compare packets in decode order within each stream. Interleaving can legitimately change.
    jq -es '
        def streams: [.streams[] | {codec_name,profile,level,width,height,pix_fmt,sample_rate,channels,extradata_hash}] | sort_by(.codec_name);
        def packets($kind): [.packets[] | select(.codec_type==$kind)];
        def us: (tonumber * 1000000 | round);
        def delta_us($a; $b): ((($a | us) - ($b | us)) | fabs);
        def payload: [.data_hash, .size, (.flags | contains("K"))];
        .[0] as $input | .[1] as $output |
        if ($output.format.format_name | contains("matroska") | not) then error("wrong container")
        elif ($input | streams) != ($output | streams) then error("stream configuration changed")
        elif delta_us($input.format.duration; $output.format.duration) > 1000 then error("presentation duration changed")
        else
            ($input.streams[].codec_type) as $kind |
            ($input | packets($kind)) as $a | ($output | packets($kind)) as $b |
            if ($a | length) == 0 or ($a | length) != ($b | length) then error("packet count changed for \($kind)")
            else
                range(0; $a | length) as $i |
                if $a[$i].data_hash == null or ($a[$i] | payload) != ($b[$i] | payload) then error("payload or key flag changed on \($kind) packet \($i)")
                elif delta_us($a[$i].pts_time; $b[$i].pts_time) > 1000 then error("PTS changed on \($kind) packet \($i)")
                else true end
            end
        end' "$clip.mp4.json" "$clip.mkv.json" > /dev/null
    test -s "$clip.mp4.yuv"
    cmp "$clip.mp4.yuv" "$clip.mkv.yuv"
    if test "$clip" != video; then
        # Priming and trailing padding affect the first and last decoded samples.
        jq -es '
            def trim: [.packets[] | select(.codec_type=="audio")] |
                [.[0].side_data_list[].skip_samples, .[-1].side_data_list[].discard_padding];
            (.[0] | trim) as $source | ($source | length)==2 and all($source[]; .>0) and (.[1] | trim)==$source
        ' "$clip.mp4.json" "$clip.mkv.json" > /dev/null
        test -s "$clip.mp4.pcm"
        cmp "$clip.mp4.pcm" "$clip.mkv.pcm"
    fi
done
jq -e '[.packets[] | select(.codec_type=="video") | .pts] | length==30 and . != sort' av.mp4.json > /dev/null
jq -e '.streams[0].codec_name=="aac" and .streams[0].channels==1' mono.mp4.json > /dev/null

ffmpeg -v error -f lavfi -i testsrc2=s=160x96:r=24 -frames:v 3 -c:v mpeg4 unsupported.mp4
ffmpeg -v error -i av.mp4 -map 0:v -map 0:a -c:v copy -c:a alac alac.mp4
ffmpeg -v error -i av.mp4 -map 0:v -map 0:a -map 0:a -c copy two-audio.mp4
ffmpeg -v error -i av.mp4 -map 0:v -map 0:v -map 0:a -c copy two-video.mp4
printf 'invalid' > broken.mp4
printf 'keep' > existing.mkv
refuse_copy() {
    status=0
    PATH=/nonexistent "$encode" -i "$1" -c copy "$2" 2>>refusals.log || status=$?
    test "$status" = 1 || test "$status" = 2 || { echo "Unexpected exit $status for $1 to $2"; exit 1; }
}
refuse_copy av.mp4 existing.mkv
test "$(cat existing.mkv)" = keep
for bad in unsupported alac two-audio two-video broken missing; do
    refuse_copy "$bad.mp4" "$bad.mkv"
    test ! -e "$bad.mkv"
done
echo 'PASS copy payloads, codec records, key flags, PTS, decoded video, AAC trim, decoded PCM and refusals'
sh "$root/tests/remux_metadata.sh" "$PWD/av.mp4"
