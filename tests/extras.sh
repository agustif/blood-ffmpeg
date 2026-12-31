#!/bin/sh
# Exercise both Nero plus QuickTime chapter metadata and the QuickTime-only fallback.
# Only the video samples belong in MKV blocks. Chapters are container metadata.
set -eu
root="$(cd "$(dirname "$0")/.." && pwd)"
base="${BFFMPEG_TEST_ROOT:-${TMPDIR:-/tmp}}"
mkdir -p "$base"
work="$(mktemp -d "$base/extras.XXXXXX")"
echo "Chapter evidence in $work"
cd "$work"
cat > chapters.txt <<'META'
;FFMETADATA1
title=Vídeo de prueba
artist=Ángela
album=Sesión 1
date=2026
comment=Prueba · capítulo
[CHAPTER]
TIMEBASE=1/1000
START=0
END=375
title=Prólogo
[CHAPTER]
TIMEBASE=1/1000
START=375
END=1000
title=Finé · 東京
META
for variant in nero quicktime; do
    mkdir "$variant"
    cd "$variant"
    set --
    if test "$variant" = quicktime; then set -- -movflags +disable_chpl; fi
    ffmpeg -v error -f lavfi -i testsrc2=s=160x96:r=24:d=1 -f ffmetadata -i ../chapters.txt \
        -map 0:v:0 -map_metadata 1 -map_chapters 1 -c:v libx264 -threads:v 1 -preset ultrafast \
        -bf 0 -g 6 -pix_fmt yuv420p "$@" chaptered.mp4
    if test "$variant" = quicktime; then
        if LC_ALL=C grep -aFq chpl chaptered.mp4; then exit 1; fi
    else
        LC_ALL=C grep -aFq chpl chaptered.mp4
    fi
    PATH=/nonexistent "$root/build/bffmpeg" -i chaptered.mp4 -c copy chaptered.mkv

    for file in chaptered.mp4 chaptered.mkv; do
        ffprobe -v error -show_chapters -show_format -show_entries stream=codec_type,codec_tag_string -of json "$file" > "$file.json"
        # Compare absolute times across container-specific chapter IDs and time bases.
        jq -e '
            .format.tags.title == "Vídeo de prueba" and
            (.format.tags.ARTIST // .format.tags.artist) == "Ángela" and
            (.format.tags.ALBUM // .format.tags.album) == "Sesión 1" and
            (.format.tags.DATE // .format.tags.date) == "2026" and
            (.format.tags.COMMENT // .format.tags.comment) == "Prueba · capítulo" and
            [.chapters[] | [.tags.title, (.start_time|tonumber), (.end_time|tonumber)]] ==
                [["Prólogo",0,0.375],["Finé · 東京",0.375,1]]
        ' "$file.json" > /dev/null
        ffprobe -v error -select_streams v:0 -show_data_hash sha256 \
            -show_entries packet=data_hash,size,flags -of json "$file" > "$file.packets"
        jq -e '(.packets|length)==24 and all(.packets[]; .data_hash | startswith("SHA256:"))' "$file.packets" >/dev/null
        ffmpeg -v error -xerror -ss 0.750 -i "$file" -map 0:v:0 -fps_mode passthrough -pix_fmt yuv420p -f rawvideo "$file.tail"
    done
    jq -e 'any(.streams[]; .codec_tag_string=="text")' chaptered.mp4.json >/dev/null
    jq -e '(.format.format_name|contains("matroska")) and [.streams[].codec_type]==["video"]' chaptered.mkv.json >/dev/null
    cmp chaptered.mp4.packets chaptered.mkv.packets
    # Six frames from the final keyframe through EOF.
    test "$(wc -c < chaptered.mp4.tail)" -eq 138240
    cmp chaptered.mp4.tail chaptered.mkv.tail
    cd ..
done
echo 'PASS global tags, Nero and QuickTime-only UTF-8 chapters, exact packet hashes and decoded seek frames'
