#!/bin/bash
# macOS smoke gate. FFmpeg prepares fixtures and independently checks Blood outputs.
set -euo pipefail
export LC_ALL=C BLOOD_THREADS=1
umask 077
root="$(cd "$(dirname "$0")/.." && pwd)"
encoder="$root/build/bffmpeg"
base="${BFFMPEG_TEST_ROOT:-${TMPDIR:-/tmp}}"
mkdir -p "$base"
work="$(mktemp -d "$base/run.XXXXXX")"
echo "Performance evidence in $work"
cd "$work"
{
    uname -smr
    /usr/sbin/sysctl -n machdep.cpu.brand_string
    sw_vers -productVersion
    "${BLOOD:-$HOME/.local/share/blood/0.0.28/blood}" --version
    ffmpeg -version | sed -n '1p'
    echo "BLOOD_THREADS=$BLOOD_THREADS"
    shasum -a 256 "$encoder"
} > host.txt

# Increase payload size fourfold for FFV1, then increase index length eightfold
# with tiny H.264 samples. No fixture or output needs a large decoded copy.
for n in 50 200; do
    ffmpeg -v error -f lavfi -i testsrc2=s=640x360:r=25 -frames:v "$n" -pix_fmt yuv420p -f rawvideo "raw-$n.yuv"
    ffmpeg -v error -f lavfi -i "anoisesrc=r=48000:d=$((n/25)):a=0.001:seed=17" -ac 2 -f s16le "raw-$n.pcm"
done
for n in 2000 16000; do
    ffmpeg -v error -f lavfi -i color=black:s=16x16:r=100 -frames:v "$n" -threads:v 1 \
        -c:v libx264 -preset ultrafast -g 100 -bf 0 -video_track_timescale 1000 "copy-$n.mp4"
done
shasum -a 256 ./*.yuv ./*.pcm ./*.mp4 > inputs.sha256

# Interleave three fresh processes per case. The first cycle also warms the filesystem cache.
run=0
for case_id in raw-50 copy-16000 raw-200 copy-2000 \
               copy-2000 raw-200 copy-16000 raw-50 \
               raw-200 copy-2000 raw-50 copy-16000; do
    run=$((run + 1))
    out="$case_id-$run.mkv"
    if [[ $case_id == raw-* ]]; then
        args=(-s 640x360 -r 25 -i "$case_id.yuv" -i "$case_id.pcm")
    else
        args=(-i "$case_id.mp4" -c copy)
    fi
    PATH=/nonexistent /usr/bin/time -lp "$encoder" "${args[@]}" "$out" 2>"$run.time" || {
        cat "$run.time" >&2
        exit 1
    }
    jq -Rsec --arg id "$case_id" --argjson run "$run" --argjson size "$(stat -f %z "$out")" '
        split("\n") as $lines |
        [$lines[] | capture("^real +(?<s>[0-9.]+)$").s | tonumber] as $sec |
        [$lines[] | capture("^ +(?<rss>[0-9]+) +maximum resident set size$").rss | tonumber] as $rss |
        if ($sec|length)!=1 or ($rss|length)!=1 or $rss[0]<=0 or $size<=0 then error("missing measurement")
        else {id:$id, run:$run, seconds:$sec[0], rss:$rss[0], output_bytes:$size} end
    ' "$run.time" >> runs.jsonl
done
for case_id in raw-50 raw-200 copy-2000 copy-16000; do
    set -- "$case_id"-*.mkv
    test "$#" -eq 3
    cmp "$1" "$2"
    cmp "$1" "$3"
    if [[ $case_id == raw-* ]]; then
        ffmpeg -v error -xerror -i "$1" -map 0:v -fps_mode passthrough -f rawvideo - | cmp "$case_id.yuv" -
        ffmpeg -v error -xerror -i "$1" -map 0:a -f s16le - | cmp "$case_id.pcm" -
    else
        for file in "$case_id.mp4" "$1"; do
            ffprobe -v error -show_data_hash sha256 -show_entries packet=data_hash,size,pts_time,flags \
                -of csv=p=0 "$file" > "$file.csv"
            test "$(grep -c 'SHA256:' "$file.csv")" -eq "${case_id#copy-}"
        done
        cmp "$case_id.mp4.csv" "$1.csv"
    fi
done

# Sample a separate direct child so lsof never runs inside a timed trial.
PATH=/nonexistent "$encoder" -s 640x360 -r 25 -i raw-200.yuv -i raw-200.pcm observed.mkv 2>observed.log &
child=$!
deadline=$((SECONDS + 10))
while (( SECONDS < deadline )) && kill -0 "$child" 2>/dev/null && [[ $(jobs -pr) == "$child" ]]; do
    /usr/sbin/lsof -nP -a -p "$child" +L1 -F fnks >> spool.log 2>>lsof.log || true
    sleep 0.01
done
wait "$child"
cmp observed.mkv raw-200-3.mkv
ffprobe -v error -show_entries packet=size -of json observed.mkv | jq -e '[.packets[].size | tonumber] | add' > payload.bytes
jq -Rse --arg pid "$child" --argjson logical "$(cat payload.bytes)" --argjson staged "$(stat -f %z observed.mkv)" '
    [split("\np")[] | select(startswith($pid + "\n") or startswith("p" + $pid + "\n")) |
        split("\nf")[] | select(contains("\nk0\n") and contains("/.observed.mkv.blood-tmp-"+$pid+"-")) |
        capture("\ns(?<size>[0-9]+)\n").size | tonumber] as $seen |
    if ($seen|max) <= 0 or ($seen|max) > $logical then error("unlinked spool sample missing or invalid")
    else {samples:($seen|length), sampled_max_bytes:($seen|max), spool_logical_bytes:$logical,
          stage_bytes:$staged, combined_logical_bytes:($logical+$staged)} end
' spool.log > disk.json

# Compare medians within the same invocation. The short case carries 20 ms of timer slack.
jq -se '
    group_by(.id) | map(
        if length!=3 then error("missing timing run")
        else {id:.[0].id, median_seconds:(map(.seconds)|sort|.[1]), median_rss:(map(.rss)|sort|.[1])} end
    ) | INDEX(.id) |
    def gate($small;$large;$factor;$mib):
        .[$small] as $a | .[$large] as $b |
        if $a==null or $b==null then error("missing workload")
        elif $b.median_rss > $a.median_rss + $mib * 1048576 then error($large+" RSS growth above budget")
        elif $b.median_seconds > 4 * $factor * ($a.median_seconds + 0.02) then error($large+" time growth above budget")
        else . end;
    gate("raw-50";"raw-200";4;16) | gate("copy-2000";"copy-16000";8;32)
' runs.jsonl > medians.json
cat medians.json disk.json
shasum -a 256 ./*.mkv ./*.csv > outputs.sha256
rm ./*.pcm ./*.yuv ./*.mp4 ./*.mkv
echo 'PASS lossless and copy scaling, packet checksums, decoded bytes, deterministic outputs and anonymous spool observation'
