#!/bin/bash
# macOS streaming gate. Time only the Blood executable. Keep evidence in a new session directory.
set -eu
set -o pipefail
export LC_ALL=C
root="$(cd "$(dirname "$0")/.." && pwd)"
base="${BFFMPEG_TEST_ROOT:-${TMPDIR:-/tmp}}"
mkdir -p "$base"
work="$(mktemp -d "$base/streaming.XXXXXX")"
echo "Streaming evidence in $work"
cd "$work"
encoder="$root/build/bffmpeg"
mkdir outputs scratch
export TMPDIR="$work/scratch"
shasum -a 256 "$encoder" > encoder.sha256

# Measure increasing clip lengths with fixed dimensions and frame rate.
video_fixture() {
    ffmpeg -v error -f lavfi -i testsrc2=s=640x360:r=25 -frames:v "$1" -pix_fmt yuv420p -f rawvideo "$2"
}
compare_raw() {
    ffmpeg -v error -xerror -i "$1" -map 0:v:0 -fps_mode passthrough -pix_fmt yuv420p -f rawvideo - | /usr/bin/cmp "$2" -
    ffmpeg -v error -xerror -i "$1" -map 0:a:0 -f s16le - | /usr/bin/cmp "$3" -
}
for n in 1 2 4 8; do
    video_fixture "$((n * 25))" "$n.yuv"
    ffmpeg -v error -f lavfi -i "anoisesrc=r=48000:d=$n:a=0.001:seed=17" -ac 2 -f s16le "$n.pcm"
done

# Interleave three independent process measurements per input length.
r=0
for n in 1 4 2 8 8 2 4 1 4 1 8 2; do
    r=$((r + 1))
    out="outputs/$r-$n.mkv"
    PATH=/nonexistent /usr/bin/time -l "$encoder" -s 640x360 -r 25 -i "$n.yuv" -i "$n.pcm" "$out" 2> "$r-$n.time" || {
        cat "$r-$n.time" >&2
        exit 1
    }
    jq -Rne --argjson seconds "$n" --argjson run "$r" --argjson bytes "$(stat -f %z "$out")" '
        [inputs | capture("^ +(?<rss>[0-9]+) +maximum resident set size$").rss | tonumber] |
        if length == 1 and .[0] > 0 then
            {seconds:$seconds, run:$run, output_bytes:$bytes, rss_bytes:.[0]}
        else error("missing or ambiguous macOS RSS") end
    ' -c "$r-$n.time" >> runs.jsonl
done
jq -se '
    group_by(.seconds) | map(
        [.[].rss_bytes] | sort
    ) as $rss |
    if length != 4 or any(.[]; length != 3) then error("incomplete RSS measurements")
    else [range(0;length) as $i |
        {seconds:.[$i][0].seconds, output_bytes:.[$i][0].output_bytes,
         median_mib:($rss[$i][1]/1048576), min_mib:($rss[$i][0]/1048576), max_mib:($rss[$i][-1]/1048576)}]
    end
' runs.jsonl > rss.json
cat rss.json
for n in 1 2 4 8; do
    set -- outputs/*-"$n".mkv
    test "$#" -eq 3
    /usr/bin/cmp "$1" "$2"
    /usr/bin/cmp "$1" "$3"
    compare_raw "$1" "$n.yuv" "$n.pcm"
done

# Force the community writer past its 5 MiB cluster budget in less than one second.
ffmpeg -v error -f lavfi -i testsrc2=s=640x360:r=25 -vf 'noise=alls=100:allf=t+u:all_seed=11' \
    -frames:v 25 -pix_fmt yuv420p -f rawvideo noisy.yuv
PATH=/nonexistent "$encoder" -s 640x360 -r 25 -i noisy.yuv outputs/noisy.mkv
test "$(stat -f %z outputs/noisy.mkv)" -gt 5242880
ffmpeg -v error -xerror -i outputs/noisy.mkv -map 0:v:0 -fps_mode passthrough -pix_fmt yuv420p -f rawvideo - | /usr/bin/cmp noisy.yuv -

# 780 complete frames occupy 269,568,000 bytes. Keep audio deliberately shorter.
video_fixture 780 long.yuv
test "$(stat -f %z long.yuv)" -eq 269568000
PATH=/nonexistent /usr/bin/time -l "$encoder" -s 640x360 -r 25 -i long.yuv -i 1.pcm outputs/long.mkv 2> long.time || {
    cat long.time >&2
    exit 1
}
compare_raw outputs/long.mkv long.yuv 1.pcm
# Seek independently in a raw file and in the completed Matroska index.
ffmpeg -v error -f rawvideo -video_size 640x360 -pix_fmt yuv420p -framerate 25 \
    -ss 30 -i long.yuv -c:v copy -f rawvideo seek.yuv
test "$(stat -f %z seek.yuv)" -eq 10368000
ffmpeg -v error -xerror -ss 30 -i outputs/long.mkv -map 0:v:0 -fps_mode passthrough -pix_fmt yuv420p -f rawvideo - | /usr/bin/cmp seek.yuv -
ffprobe -v error -show_entries stream=codec_name,time_base,channels,sample_rate:format=duration:packet=pts,stream_index,flags \
    -of json outputs/long.mkv > long.json
jq -e '
    [.packets[] | select(.stream_index==0)] as $video |
    [.streams[].codec_name]==["ffv1","flac"] and all(.streams[]; .time_base=="1/1000") and
    .streams[1].channels==2 and .streams[1].sample_rate=="48000" and
    (.format.duration|tonumber)==31.2 and [.packets[].pts]==([.packets[].pts] | sort) and
    [$video[].pts]==[range(0;31200;40)] and all($video[]; .flags | contains("K")) and
    [.packets[] | select(.stream_index==1) | .pts]==[0,85,171,256,341,427,512,597,683,768,853,939]
' long.json > /dev/null
ffprobe -v error -select_streams a:0 -show_frames -show_entries frame=pts,nb_samples -of json outputs/long.mkv > audio.json
jq -e '([.frames[].nb_samples] | add)==48000 and .frames[-1]=={"pts":939,"nb_samples":2944}' audio.json > /dev/null

# Detect leaked staging names after successful writes and refusals, including hidden files.
test "$(find outputs -mindepth 1 -maxdepth 1 | wc -l)" -eq 14
test -z "$(find scratch -mindepth 1 -maxdepth 1)"
mkdir refusals
printf 'preserve' > refusals/keep.mkv
printf 'x' > partial.yuv
refuse() {
    status=0
    PATH=/nonexistent "$encoder" -s 640x360 -r 25 -i "$1" -i 1.pcm "$2" 2>>refusals.log || status=$?
    test "$status" = 1 || test "$status" = 2 || { echo "Unexpected exit $status for $1 to $2"; exit 1; }
    test "$(find refusals -mindepth 1 -maxdepth 1)" = refusals/keep.mkv
    test -z "$(find scratch -mindepth 1 -maxdepth 1)"
}
refuse 1.yuv refusals/keep.mkv
test "$(cat refusals/keep.mkv)" = preserve
refuse partial.yuv refusals/partial.mkv
shasum -a 256 outputs/*.mkv > outputs.sha256
# Retain outputs, probes and timing logs. Release the regenerable raw fixtures after success.
rm long.yuv noisy.yuv seek.yuv 1.yuv 2.yuv 4.yuv 8.yuv 1.pcm 2.pcm 4.pcm 8.pcm
echo 'PASS 780 frames over 256 MiB, 48,000 stereo pairs, short FLAC tail, clocks, seek, noisy frames, deterministic encodes, refusals and cleanup'
