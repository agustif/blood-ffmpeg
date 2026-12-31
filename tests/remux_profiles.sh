#!/bin/sh
# FFmpeg creates independent AVC containers. Compare both coded packets and presented frames.
set -eu
export LC_ALL=C
root="$(cd "$(dirname "$0")/.." && pwd)"
base="${BFFMPEG_TEST_ROOT:-${TMPDIR:-/tmp}}"
mkdir -p "$base"
work="$(mktemp -d "$base/profiles.XXXXXX")"
echo "Remux profile evidence in $work"
cd "$work"
encode="$root/build/bffmpeg"

ffmpeg -v error -f lavfi -i testsrc2=s=160x96:r=25 -frames:v 24 -c:v libx264 -threads:v 1 \
    -preset ultrafast -bf 0 -g 6 -pix_fmt yuv420p base.mp4
ffmpeg -v error -display_rotation 90 -i base.mp4 -map 0:v:0 -c copy -metadata:s:v:0 language=spa -aspect 20:9 rotated.mov
ffmpeg -v error -i base.mp4 -map 0:v:0 -c copy -movflags +empty_moov+frag_keyframe+default_base_moof fragmented.mp4
# Change pasp and nclx in the container only. Keep the original AVC configuration.
for range in tv pc; do
    ffmpeg -v error -i base.mp4 -map 0:v:0 -c copy -aspect 20:9 -color_primaries bt709 -color_trc bt709 \
        -colorspace bt709 -color_range "$range" -movflags +write_colr "$range.mp4"
done
ffmpeg -v error -i base.mp4 -vf "select='if(lt(n,8),1,not(mod(n,2)))'" -fps_mode vfr \
    -c:v libx264 -threads:v 1 -preset ultrafast -bf 0 -g 6 -pix_fmt yuv420p variable.mp4

inspect() {
    ffprobe -v error -show_data_hash sha256 -show_packets -show_streams -show_format -of json "$1" > "$1.json"
}
inspect base.mp4
# The decode table and presentation gaps differ. Each B-frame references a
# packet that is already decoded and may present later.
ffmpeg -v error -i base.mp4 -vf "select='not(eq(mod(n,4),2))'" -fps_mode vfr \
    -c:v libx264 -threads:v 1 -preset veryfast -bf 2 -g 24 -x264-params b-adapt=0:scenecut=0 -pix_fmt yuv420p reordered.mp4
ffmpeg -v error -i reordered.mp4 -map 0:v:0 -c copy reordered.ref.mkv
inspect reordered.ref.mkv
for input in rotated.mov fragmented.mp4 tv.mp4 pc.mp4 variable.mp4 reordered.mp4; do
    output="${input%.*}.mkv"
    PATH=/nonexistent "$encode" -i "$input" -c copy "$output"
    for file in "$input" "$output"; do
        inspect "$file"
        ffmpeg -v error -xerror -i "$file" -map 0:v:0 -fps_mode passthrough -enc_time_base:v 1/1000 -pix_fmt yuv420p -f rawvideo "$file.yuv"
    done
    case "$input" in
        variable.mp4) frames=16 ;;
        reordered.mp4) frames=18 ;;
        *) frames=24 ;;
    esac
    # All source presentation times are whole milliseconds. No timestamp tolerance is needed.
    jq -es --argjson count "$frames" '
        def picture: .streams[0] | {codec_name,profile,level,width,height,pix_fmt,extradata_hash,
            sample_aspect_ratio,display_aspect_ratio,color_range,color_space,color_transfer,color_primaries,
            rotation:[.side_data_list[]? | .rotation | numbers]};
        def packets: [.packets[] | [.pts_time,.data_hash,.size,(.flags | contains("K"))]];
        .[0] as $a | .[1] as $b |
        ($b.format.format_name | contains("matroska")) and
        ($a.streams|length)==1 and ($b.streams|length)==1 and
        $a.streams[0].codec_name=="h264" and $a.streams[0].width==160 and $a.streams[0].height==96 and
        $a.streams[0].extradata_hash!=null and ($a|picture)==($b|picture) and
        ($a.packets|length)==$count and all($a.packets[]; .data_hash!=null and .pts_time!=null) and
        ($a|packets)==($b|packets) and ($a.format.duration|tonumber)>0 and $a.format.duration==$b.format.duration
    ' "$input.json" "$output.json" > /dev/null
    test "$(stat -f %z "$input.yuv")" -eq "$((160 * 96 * 3 * frames / 2))"
    cmp "$input.yuv" "$output.yuv"
done

jq -es '
    .[0].format.tags.major_brand=="qt  " and
    all(.[]; .streams[0].tags.language=="spa" and .streams[0].sample_aspect_ratio=="4:3" and
         .streams[0].display_aspect_ratio=="20:9" and [.streams[0].side_data_list[].rotation]==[90])
' rotated.mov.json rotated.mkv.json > /dev/null
ffprobe -v trace -show_streams fragmented.mp4 > /dev/null 2> fragmented.trace
test "$(grep -c "type:'moof' parent:'root'" fragmented.trace)" -eq 4
for range in tv pc; do
    jq -es --arg range "$range" '
        .[0].streams[0] as $plain | .[1].streams[0] as $override |
        $plain.sample_aspect_ratio=="1:1" and $plain.color_space==null and
        $plain.extradata_hash==$override.extradata_hash and
        $override.sample_aspect_ratio=="4:3" and $override.display_aspect_ratio=="20:9" and
        [$override.color_range,$override.color_space,$override.color_primaries,$override.color_transfer]==[$range,"bt709","bt709","bt709"]
    ' base.mp4.json "$range.mp4.json" > /dev/null
done

# Compare explicit packet durations separately from the presentation timeline.
# Require explicit BlockDuration including non-key pictures with backward references.
ffmpeg -v error -i variable.mp4 -map 0:v:0 -c copy reference.mkv
inspect reference.mkv
jq -es '
    def durations: [.packets[].duration_time];
    .[0] as $src | .[1] as $out | .[2] as $ref |
    ($src | durations) as $expected | ($out | durations) as $actual |
    if $expected != ([range(8) | "0.040000"] + [range(7) | "0.080000"] + ["0.040000"]) or
        $expected != ($ref | durations) or $src.format.duration != "0.920000" then error("invalid VFR control")
    else
        [range(0;16) as $i | select($actual[$i]!=$expected[$i]) |
            {packet:$i,expected:$expected[$i],actual:$actual[$i]}] as $diff |
        if ($diff|length) == 0 and
           $out.streams[0].avg_frame_rate==$src.streams[0].avg_frame_rate and
           $out.streams[0].r_frame_rate==$ref.streams[0].r_frame_rate then
            {packet_duration_differences:$diff, count:($diff|length)}
        else error("unexpected VFR packet duration or frame rate difference") end
    end
' variable.mp4.json variable.mkv.json reference.mkv.json > duration-comparison.json
jq -r '"VFR packet duration differences against FFmpeg: \(.count) of 16 (see duration-comparison.json)"' duration-comparison.json

# Compare the presentation order separately from the sequence of packets on disk.
jq -es '
    def records: [.packets[] | [.pts_time,.duration_time,.data_hash,.size,(.flags|contains("K"))]];
    .[0] as $input | .[1] as $copy | .[2] as $ref |
    ([$input.packets[].pts] | . != sort) and
    ([$input.packets[].duration_time] | unique)==["0.040000","0.080000"] and
    ($input|records)==($ref|records) and ($copy|records)==($ref|records) and
    all(.[]; .streams[0].avg_frame_rate=="75/4" and .format.duration=="0.960000") and
    $copy.streams[0].r_frame_rate==$ref.streams[0].r_frame_rate
' reordered.mp4.json reordered.mkv.json reordered.ref.mkv.json > /dev/null

# Fragmented audio and video can use different clocks. Check each track in decode order.
ffmpeg -v error -i base.mp4 -f lavfi -i 'anoisesrc=r=48000:d=0.96:a=0.001:seed=9' \
    -map 0:v:0 -map 1:a -c:v copy -c:a aac -ac 2 -ar 48000 -b:a 96k \
    -movflags +empty_moov+frag_keyframe+default_base_moof frag-av.mp4
ffprobe -v trace -show_streams frag-av.mp4 > /dev/null 2> frag-av.trace
test "$(grep -c "type:'moof' parent:'root'" frag-av.trace)" -eq 4
PATH=/nonexistent "$encode" -i frag-av.mp4 -c copy frag-av.mkv
for file in frag-av.mp4 frag-av.mkv; do
    inspect "$file"
    ffmpeg -v error -xerror -i "$file" -map 0:v:0 -fps_mode passthrough -enc_time_base:v 1/1000 \
        -pix_fmt yuv420p -f rawvideo "$file.yuv" -map 0:a:0 -f s16le "$file.pcm"
done
test "$(stat -f %z frag-av.mp4.yuv)" -eq 552960
test "$(stat -f %z frag-av.mp4.pcm)" -eq 188416
cmp frag-av.mp4.yuv frag-av.mkv.yuv
cmp frag-av.mp4.pcm frag-av.mkv.pcm
jq -es '
    def setup: [.streams[] | {codec_name,profile,width,height,sample_rate,channels,extradata_hash}];
    def ms: (tonumber * 1000 | round);
    def packets($kind): [.packets[] | select(.codec_type==$kind) |
        [.data_hash,.size,(.flags|contains("K")),(.pts_time|ms),(.duration_time|ms)]];
    .[0] as $src | .[1] as $out |
    [$src.streams[].codec_name]==["h264","aac"] and all($src.streams[]; .extradata_hash!=null) and
    ($src|setup)==($out|setup) and ($src.format.duration|ms)==($out.format.duration|ms) and
    ($src|packets("video")|length)==24 and ($src|packets("audio")|length)==46 and
    all($src.packets[]; .data_hash!=null) and
    all("video","audio"; . as $kind | ($src|packets($kind))==($out|packets($kind)))
' frag-av.mp4.json frag-av.mkv.json > /dev/null

# A valid initialization segment without any fragments, then a declared mdat missing its data.
ffmpeg -v error -i base.mp4 -map 0:v:0 -c copy -frames:v 0 \
    -movflags +empty_moov+frag_keyframe+default_base_moof init-only.mp4
head -c "$(jq -er '.packets[0].pos' fragmented.mp4.json)" fragmented.mp4 > truncated.mp4
for bad in init-only truncated; do
    status=0
    PATH=/nonexistent "$encode" -i "$bad.mp4" -c copy "$bad.mkv" 2> "$bad.log" || status=$?
    test "$status" = 2
    test ! -e "$bad.mkv"
done
grep -Fq 'no fragments' init-only.log
grep -Fq 'box runs past its parent' truncated.log
echo 'PASS 154 video and 46 audio packet hashes, PTS, MOV rotation, fragmented A/V, aspect, color and reordered VFR'
