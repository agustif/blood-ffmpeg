#!/bin/sh
# Use independent packet and decoded-sample checks for every selected source ordinal.
set -eu
root="$(cd "$(dirname "$0")/.." && pwd)"
base="${BFFMPEG_TEST_ROOT:-${TMPDIR:-/tmp}}"
mkdir -p "$base"
work="$(mktemp -d "$base/maps.XXXXXX")"
echo "Track selection evidence in $work"
cd "$work"
encode="$root/build/bffmpeg"
input=tracks.mp4

# Interleave kinds, vary lengths and layouts, and mark the second video and audio non-default.
ffmpeg -v error -f lavfi -i testsrc2=s=160x96:r=25:d=0.48 \
    -f lavfi -i 'anoisesrc=r=48000:d=0.4:a=0.01:seed=17' \
    -f lavfi -i testsrc2=s=96x64:r=20:d=0.35 \
    -f lavfi -i 'anoisesrc=r=44100:d=0.3:a=0.01:seed=31' \
    -map 0:v -map 1:a -map 2:v -map 3:a \
    -c:v libx264 -threads:v 1 -preset veryfast -bf 2 -g 6 -pix_fmt yuv420p \
    -c:a aac -ac:a:0 2 -ac:a:1 1 -b:a 96k \
    -metadata:s:0 language=eng -metadata:s:0 title=Main \
    -metadata:s:1 language=fra -metadata:s:1 title=Stereo \
    -metadata:s:2 language=ita -metadata:s:2 title=Alternate \
    -metadata:s:3 language=spa -metadata:s:3 title=Mono \
    -disposition:0 default -disposition:1 default -disposition:2 0 -disposition:3 0 tracks.mp4

inspect() {
    ffprobe -v error -show_data_hash sha256 -show_packets -show_streams -show_format -of json "$1" > "$1.json"
}

decode() {
    case "$(jq -r --argjson i "$2" '.streams[$i].codec_type' "$1.json")" in
        video) ffmpeg -v error -xerror -i "$1" -map "0:$2" -fps_mode passthrough -pix_fmt yuv420p -f rawvideo "$1.$2.raw" ;;
        audio) ffmpeg -v error -xerror -i "$1" -map "0:$2" -f s16le "$1.$2.raw" ;;
        subtitle) ffmpeg -v error -xerror -i "$1" -map "0:$2" -c:s srt -f srt "$1.$2.raw" ;;
        *) exit 1 ;;
    esac
    test -s "$1.$2.raw"
}

inspect tracks.mp4
jq -e '
    [.streams[].codec_name] == ["h264","aac","h264","aac"] and
    [.streams[].disposition.default] == [1,1,0,0] and
    [.streams[].tags.language] == ["eng","fra","ita","spa"] and
    [.streams[] | select(.codec_type=="audio") | .channels] == [2,1]
' tracks.mp4.json >/dev/null
titles='["Main","Stereo","Alternate","Mono"]'
for i in 0 1 2 3; do decode tracks.mp4 "$i"; done

mapped() {
    out="$1.mkv"
    order=$2
    shift 2
    PATH=/nonexistent "$encode" -i "$input" "$@" -c copy "$out"
    inspect "$out"
    # Ordinals refer to MP4 source streams. Matroska reassigns indexes in requested order.
    jq -es --argjson order "$order" --argjson titles "$titles" '
        def metadata: [.tags.language,.disposition.default,.disposition.forced];
        def properties: [.codec_name,.profile,.width,.height,.sample_rate,.channels,.extradata_hash];
        def packets($id): [.packets[] | select(.stream_index==$id)];
        def payload: [.data_hash,.size,(.flags|contains("K"))];
        def us: (tonumber * 1000000 | round);
        .[0] as $src | .[1] as $dst |
        ([$order[] | $src.streams[.].duration | us] | max) as $end |
        if ($dst.format.format_name | contains("matroska") | not) then error("wrong container")
        elif ($dst.streams|length) != ($order|length) then error("wrong stream count")
        elif ((($dst.format.duration|us)-$end)|fabs)>1000 then error("duration includes an omitted track")
        else
            range(0; $order|length) as $j | $order[$j] as $i |
            ($src|packets($i)) as $a | ($dst|packets($j)) as $b |
            if ($src.streams[$i]|metadata) != ($dst.streams[$j]|metadata) or $dst.streams[$j].tags.title != $titles[$i]
                then error("metadata mismatch from source \($i) to output \($j)")
            elif $src.streams[$i].codec_name == "mov_text" then
                # tx3g has a two-byte length. Empty gap packets must not become subtitle blocks.
                if $dst.streams[$j].codec_name != "subrip" or
                   [$a[] | select((.size|tonumber)>2) | [.pts_time,.duration_time]] != [$b[] | [.pts_time,.duration_time]]
                then error("subtitle type or cue timing changed for source \($i)") else true end
            elif ($src.streams[$i]|properties) != ($dst.streams[$j]|properties) then error("codec properties changed for source \($i)")
            elif ($a|length)==0 or ($a|length)!=($b|length) then error("packet count changed for source \($i)")
            else
                range(0; $a|length) as $k |
                if $a[$k].data_hash==null or ($a[$k]|payload)!=($b[$k]|payload)
                    then error("packet \($k) changed for source \($i)")
                elif ((($a[$k].pts_time|us)-($b[$k].pts_time|us))|fabs)>1000
                    then error("timestamp changed for packet \($k) of source \($i)")
                else true end
            end
        end' "$input.json" "$out.json" >/dev/null
    j=0
    for i in $(printf '%s' "$order" | jq -r '.[]'); do
        decode "$out" "$j"
        cmp "$input.$i.raw" "$out.$j.raw"
        j=$((j + 1))
    done
}

mapped all       '[0,1,2,3]' -map 0
mapped groups    '[1,3,0,2]' -map 0:a -map 0:v
mapped reordered '[3,2,1]'   -map 0:a:1 -map 0:v:1 -map 0:a:0
mapped subset    '[0,3]'     -map 0:v:0 -map 0:a:1
mapped audio     '[3]'       -map 0:3
mapped video     '[2]'       -map 0:v:1

mkdir rejected
printf 'keep' > rejected/existing.mkv
refuse() {
    output=$1
    shift
    status=0
    PATH=/nonexistent "$encode" -i "$input" "$@" -c copy "rejected/$output.mkv" 2>>refusals.log || status=$?
    test "$status" = 2 || { echo "Unexpected exit $status for $*"; exit 1; }
    test "$(find rejected -mindepth 1 -maxdepth 1)" = rejected/existing.mkv
    test "$(cat rejected/existing.mkv)" = keep
}
refuse existing -map 0
refuse ambiguous
refuse duplicate -map 0:a:1 -map 0:3
refuse overlap -map 0:v -map 0:v:0
for selector in '' 1 1:a 0:4 0:v:2 0:a:2 0:s 0:a: 0::1 0:-1 0:v:0:1 0:18446744073709551616; do
    refuse bad -map "$selector"
done

# Subtitle tracks bracket the A/V tracks. Explicit absolute selectors are ambiguous
# because the reader indexes A/V and subtitles separately.
cat > spanish.srt <<'EOF'
1
00:00:00,000 --> 00:00:00,080
Qué tal

2
00:00:00,200 --> 00:00:00,350
Segunda línea

EOF
cat > french.srt <<'EOF'
1
00:00:00,020 --> 00:00:00,150
Bonjour

2
00:00:00,250 --> 00:00:00,450
Déjà vu

EOF

input=extras.mp4
ffmpeg -v error -i tracks.mp4 -i spanish.srt -i french.srt \
    -map 1:s -map 0 -map 2:s -c copy -c:s mov_text \
    -metadata:s:v:0 title=Main -metadata:s:a:0 title=Stereo \
    -metadata:s:v:1 title=Alternate -metadata:s:a:1 title=Mono \
    -metadata:s:s:0 language=spa -metadata:s:s:0 title=Spanish \
    -metadata:s:s:1 language=fra -metadata:s:s:1 title=French \
    -disposition:s:0 default -disposition:s:1 0 "$input"
inspect "$input"
titles='["Spanish","Main","Stereo","Alternate","Mono","French"]'
jq -e '
    [.streams[].codec_name] == ["mov_text","h264","aac","h264","aac","mov_text"] and
    [.packets[] | select(.codec_type=="subtitle" and .size=="2") | .pts_time] == ["0.000000","0.080000","0.150000"]
' extras.mp4.json >/dev/null
for i in 0 1 2 3 4 5; do decode "$input" "$i"; done
cmp spanish.srt extras.mp4.0.raw
cmp french.srt extras.mp4.5.raw
mapped typed     '[4,3]'         -map 0:a:1 -map 0:v:1
mapped complete  '[1,2,3,4,0,5]' -map 0
mapped subtitles '[0,5]'         -map 0:s
mapped selected  '[5,3,4,0]'     -map 0:s:1 -map 0:v:1 -map 0:a:1 -map 0:s:0
mapped one       '[0]'           -map 0:s:0
PATH=/nonexistent "$root/build/bffprobe" subtitles.mkv > subtitles.probe.json
jq -e '[.streams[] | [.codec_id,.packets]] == [["S_TEXT/UTF8",2],["S_TEXT/UTF8",2]]' subtitles.probe.json >/dev/null
refuse absolute -map 0:1
refuse overlap -map 0:s -map 0:s:1
refuse missing -map 0:s:2
refuse malformed -map 0:s:

# Inline styling creates a tx3g style box. Require explicit refusal of this unsupported variant.
printf '1\n00:00:00,000 --> 00:00:00,300\n<i>Styled</i>\n\n' > styled.srt
input=styled.mp4
ffmpeg -v error -i tracks.mp4 -i styled.srt -map 0:v:0 -map 1:s -c copy -c:s mov_text "$input"
ffprobe -v error -select_streams s -show_packets -show_data -of json "$input" > styled.json
jq -e '.packets[0].data | contains("styl")' styled.json >/dev/null
refuse styled -map 0:s
echo 'PASS track selection, order, dispositions, titles, packet hashes, timing, decoded streams, UTF-8 subtitle cues and refusals'
