#!/bin/sh
# Signature-based dispatch uses the same readers regardless of filename.
set -eu
root="$(cd "$(dirname "$0")/.." && pwd)"
base="${BFFMPEG_TEST_ROOT:-${TMPDIR:-/tmp}}"
mkdir -p "$base"
work="$(mktemp -d "$base/probe.XXXXXX")"
echo "Probe evidence in $work"
cd "$work"
probe="$root/build/bffprobe"
ffmpeg -v error -f lavfi -i 'anoisesrc=r=44100:d=0.4:a=0.01:seed=17' -ac 1 -c:a aac source.m4a
ffmpeg -v error -f lavfi -i 'anoisesrc=r=44100:d=0.4:a=0.01:seed=17' -ac 1 -c:a flac source.flac
ffmpeg -v error -f lavfi -i testsrc2=s=160x96:r=24 -frames:v 8 -c:v mpeg4 source.mp4
ffmpeg -v error -i source.mp4 -c copy source.mov
ffmpeg -v error -i source.mp4 -c copy source.mkv
ffmpeg -v error -i source.mp4 -c:v libvpx source.webm

for ext in m4a flac mp4 mov mkv webm; do
    PATH=/nonexistent "$probe" "source.$ext" > "$ext.json"
    case "$ext" in
        flac) wrong=mp4 ;;
        *) wrong=flac ;;
    esac
    upper="$(printf '%s' "$ext" | tr '[:lower:]' '[:upper:]')"
    for alias in "uppercase.$upper" "bare-$ext" "wrong-$ext.$wrong"; do
        ln "source.$ext" "$alias"
        PATH=/nonexistent "$probe" "$alias" > "$alias.json"
        cmp "$ext.json" "$alias.json"
    done
done
ffprobe -v error -count_packets -show_entries stream=codec_tag_string,sample_rate,channels,nb_read_packets -of json source.m4a > expected.json
jq -e --slurpfile ref expected.json '
    $ref[0].streams[0] as $track |
    .format_name=="mp4" and (.streams|length)==1 and
    .streams[0].codec_id==$track.codec_tag_string and
    .streams[0].sample_rate==($track.sample_rate|tonumber) and
    .streams[0].channels==$track.channels and
    .streams[0].packets==($track.nb_read_packets|tonumber)
' m4a.json > /dev/null
jq -e '.codec_name=="flac" and .channels==1 and .samples_per_channel==17640' flac.json > /dev/null
for ext in mp4 mov mkv webm; do
    expected=$ext
    if test "$ext" = mkv; then expected=matroska; fi
    jq -e --arg format "$expected" '.format_name==$format and .streams[0].packets==8' "$ext.json" > /dev/null
done

refuse() {
    status=0
    PATH=/nonexistent "$probe" "$1" > "$1.stdout" 2> "$1.stderr" || status=$?
    test "$status" = "$2"
    test ! -s "$1.stdout"
    grep -Fq "$3" "$1.stderr"
}
printf 'abc' > short.mp4
printf 'plain text' > text.flac
head -c 4 source.flac > truncated.mkv
head -c 4 source.webm > truncated.mp4
head -c 8 source.mp4 > truncated.flac
refuse short.mp4 2 'truncated input signature'
refuse text.flac 2 'unsupported input signature'
refuse truncated.mkv 2 'FLAC probe'
refuse truncated.mp4 2 'Matroska byte'
refuse truncated.flac 2 'ISO BMFF byte'
refuse missing.mp4 1 'missing.mp4'
echo 'PASS M4A packet metadata, uppercase, extensionless and mislabeled files, signature and reader failures'
