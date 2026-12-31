#!/bin/sh
# The caller supplies its H.264 + AAC MP4 fixture. Preserve compressed tracks while
# changing the MP4 display matrix and adding distinct track names and languages.
set -eu
root="$(cd "$(dirname "$0")/.." && pwd)"
input="${1:?expected an AVC and AAC MP4 fixture}"
work="$(mktemp -d "$(dirname "$input")/metadata.XXXXXX")"
video_title='Vídeo principal'
audio_title='Español · Mezcla'
for angle in 90 180 270; do
    src="$work/turn-$angle.mp4"
    out="$work/turn-$angle.mkv"
    ffmpeg -v error -display_rotation "$angle" -i "$input" -map 0:v:0 -map 0:a:0 -c copy \
        -metadata:s:v:0 language=fra -metadata:s:a:0 language=spa \
        -metadata:s:v:0 "title=$video_title" -metadata:s:a:0 "title=$audio_title" \
        -metadata:s:v:0 handler_name=VideoHandler -metadata:s:a:0 handler_name=SoundHandler "$src"
    # ffprobe omits MP4 trak/udta/name even though FFmpeg writes it.
    LC_ALL=C grep -aFq "name$video_title" "$src"
    LC_ALL=C grep -aFq "name$audio_title" "$src"
    PATH=/nonexistent "$root/build/bffmpeg" -i "$src" -c copy "$out"
    for file in "$src" "$out"; do
        ffprobe -v error -show_entries stream=codec_type,width,height:stream_tags=title,language:stream_side_data=rotation:stream_disposition=default \
            -of json "$file" > "$file.json"
    done
    jq -e --slurpfile source "$src.json" --argjson angle "$angle" --arg video "$video_title" --arg audio "$audio_title" '
        $source[0].streams as $original |
        .streams as $copy |
        [$copy[].codec_type] == ["video","audio"] and
        [$copy[].tags.language] == ["fra","spa"] and
        [$copy[].tags.title] == [$video,$audio] and
        [$copy[].disposition.default] == [$original[].disposition.default] and
        $copy[0].width == $original[0].width and $copy[0].height == $original[0].height and
        ([$original[0].side_data_list[] | .rotation | numbers] | map((. + 360) % 360)) == [$angle] and
        ([$copy[0].side_data_list[] | .rotation | numbers] | map((. + 360) % 360)) == [$angle]
    ' "$out.json" >/dev/null
done

# A non-quarter-turn would lose orientation. Reject before publishing any output.
ffmpeg -v error -display_rotation 45 -i "$input" -map 0:v:0 -map 0:a:0 -c copy "$work/diagonal.mp4"
status=0
PATH=/nonexistent "$root/build/bffmpeg" -i "$work/diagonal.mp4" -c copy "$work/diagonal.mkv" 2>"$work/diagonal.log" || status=$?
test "$status" = 2
grep -Fq 'unsupported MP4 video rotation' "$work/diagonal.log"
test ! -e "$work/diagonal.mkv"
echo 'PASS track titles, languages, default flags, display rotations and unsupported transform refusal'
