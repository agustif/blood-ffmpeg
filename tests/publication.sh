#!/bin/bash
# Host-only publication tests. Signal only our direct child in a new private fixture directory.
set -euo pipefail
export LC_ALL=C
umask 077
root="$(cd "$(dirname "$0")/.." && pwd)"
base="${BFFMPEG_TEST_ROOT:-${TMPDIR:-/tmp}}"
mkdir -p "$base"
work="$(mktemp -d "$base/publication.XXXXXX")"
echo "Publication evidence in $work"
cd "$work"
encoder="$root/build/bffmpeg"
shasum -a 256 "$encoder" > encoder.sha256
shopt -s nullglob
mkdir term interrupt force race swap truncate refusals
printf 'unrelated staging lookalike\n' > sentinel
printf 'competing writer\n' > rival
printf 'x' > partial.yuv
printf 'invalid' > broken.mp4
ffmpeg -v error -f lavfi -i testsrc2=s=640x360:r=25 -vf 'noise=alls=100:allf=t+u:all_seed=11' \
    -frames:v 120 -pix_fmt yuv420p -f rawvideo frames.yuv
args=(-s 640x360 -r 25 -i frames.yuv)
printf 'case\tpid\texit\tstaging_bytes\tstaging_name\n' > observations.tsv

child=
owned() {
    [[ -n "$child" && "$(jobs -p)" == "$child" ]]
}
reap_on_failure() {
    if owned; then
        kill -KILL "$child" 2>/dev/null || true
        wait "$child" 2>/dev/null || true
    fi
}
trap reap_on_failure EXIT

# Observe active encoding through the writer's PID-scoped sibling and open, unlinked spool.
start_encode() {
    local dir=$1 deadline=$((SECONDS + 15))
    local names
    cp sentinel "$dir/.out.mkv.blood-tmp-0-unrelated"
    PATH=/nonexistent "$encoder" "${args[@]}" "$dir/out.mkv" 2>"$dir.log" &
    child=$!
    while (( SECONDS < deadline )) && owned; do
        names=("$dir"/.out.mkv.blood-tmp-"$child"-*)
        if (( ${#names[@]} == 1 )) && \
            /usr/sbin/lsof -nP -a -p "$child" +L1 -F fnks > "$dir.spool" && \
            grep -Fq "/$dir/.out.mkv.blood-tmp-$child-" "$dir.spool" && \
            grep -q '^k0$' "$dir.spool" && grep -q '^s[1-9]' "$dir.spool"; then
            stage=${names[0]}
            test -f "$stage"
            test ! -e "$dir/out.mkv"
            test "$(stat -f %Lp "$stage")" = 600
            return
        fi
        sleep 0.01
    done
    echo "No active spool observed for $dir child $child" >&2
    cat "$dir.log" >&2
    return 1
}

finish_encode() {
    local dir=$1 expected=$2 status=0 bytes=absent
    wait "$child" 2>>"$dir.log" || status=$?
    if [[ -f "$stage" ]]; then bytes=$(stat -f %z "$stage"); fi
    printf '%s\t%s\t%s\t%s\t%s\n' "$dir" "$child" "$status" "$bytes" "$stage" >> observations.tsv
    child=
    if [[ "$status" != "$expected" ]]; then
        echo "Expected exit $expected for $dir, got $status" >&2
        cat "$dir.log" >&2
        return 1
    fi
    cmp sentinel "$dir/.out.mkv.blood-tmp-0-unrelated"
}

clean_unpublished() {
    test ! -e "$1/out.mkv"
    test ! -e "$stage"
    test "$(find "$1" -mindepth 1 -maxdepth 1)" = "$1/.out.mkv.blood-tmp-0-unrelated"
}

# Cooperative cancellation must remove the stage as well as closing the spool.
cancel() {
    start_encode "$1"
    owned
    kill -s "$2" "$child"
    finish_encode "$1" "$3"
    clean_unpublished "$1"
}
cancel term TERM 143
cancel interrupt INT 130

# Wait for observable staging writes. Stop before the completed file can be linked.
start_encode force
deadline=$((SECONDS + 15))
while [[ ! -s "$stage" ]] && (( SECONDS < deadline )); do sleep 0.001; done
test -s "$stage"
owned
kill -KILL "$child"
finish_encode force 137
test ! -e force/out.mkv
test -s "$stage"
test "$(find force -mindepth 1 -maxdepth 1 | wc -l)" -eq 2
shasum -a 256 "$stage" > force.sha256
# A fresh invocation must neither reuse nor remove the previous writer's files.
PATH=/nonexistent "$encoder" "${args[@]}" force/out.mkv 2>retry.log
shasum -a 256 -c force.sha256
cmp sentinel force/.out.mkv.blood-tmp-0-unrelated
test "$(find force -mindepth 1 -maxdepth 1 | wc -l)" -eq 3
ffmpeg -v error -xerror -i force/out.mkv -fps_mode passthrough -pix_fmt yuv420p -f rawvideo - | cmp frames.yuv -

# Create the rival's name after bffmpeg has passed its existence check.
start_encode race
ln rival race/out.mkv
finish_encode race 1
grep -Fq 'race/out.mkv (File exists)' race.log
test ! -e "$stage"
test rival -ef race/out.mkv
printf 'competing writer\n' | cmp - race/out.mkv
test "$(find race -mindepth 1 -maxdepth 1 | wc -l)" -eq 2

refuse() {
    local name=$1 expected=$2 status=0
    shift 2
    PATH=/nonexistent "$encoder" "$@" 2>"$name.log" || status=$?
    test "$status" = "$expected"
    grep -q '^bffmpeg:' "$name.log"
    test -z "$(find refusals -mindepth 1 -maxdepth 1)"
}
refuse missing-parent 1 "${args[@]}" refusals/absent/out.mkv
refuse missing-input 1 -s 640x360 -r 25 -i missing.yuv refusals/out.mkv
refuse malformed-yuv 2 -s 640x360 -r 25 -i partial.yuv refusals/out.mkv
refuse malformed-mp4 2 -i broken.mp4 -c copy refusals/out.mkv
mkdir locked
chmod 500 locked
if [[ ! -w locked ]]; then
    refuse unwritable 1 "${args[@]}" locked/out.mkv
    test -z "$(find locked -mindepth 1 -maxdepth 1)"
else
    echo 'Skipped unwritable directory because this process can still write it'
fi
chmod 700 locked

# The descriptor still names the original file after a path replacement.
start_encode swap
mv frames.yuv held.yuv
cp sentinel frames.yuv
finish_encode swap 0
cmp sentinel frames.yuv
ffmpeg -v error -xerror -i swap/out.mkv -fps_mode passthrough -pix_fmt yuv420p -f rawvideo - | cmp held.yuv -
test "$(find swap -mindepth 1 -maxdepth 1 | wc -l)" -eq 2
mv -f held.yuv frames.yuv

# Truncating the open file itself must reject the next incomplete input unit.
start_encode truncate
: > frames.yuv
finish_encode truncate 2
grep -Fq 'short input at byte' truncate.log
clean_unpublished truncate
cat observations.tsv
rm frames.yuv force/out.mkv swap/out.mkv
echo 'PASS cancellation, forced termination, clean retry, rival link, filesystem and media exits, source replacement and truncation'
