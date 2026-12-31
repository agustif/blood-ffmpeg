#!/bin/sh
# Reuse host-neutral verification scripts. A cross-built ELF can be inspected without running it.
set -eu
export LC_ALL=C
root="$(cd "$(dirname "$0")/.." && pwd)"

inspect_elf() {
    report="$("${READELF:-readelf}" -hldW "$1")"
    printf '%s\n' "$report" | grep -E 'Machine:|Requesting program interpreter:|\(NEEDED\)'
    printf '%s\n' "$report" | grep -q 'Requesting program interpreter:'
    printf '%s\n' "$report" | grep -q '(NEEDED)'
}

if test "${1:-}" = --inspect-elf; then
    shift
    test "$#" -gt 0 || { echo 'Expected at least one ELF path' >&2; exit 2; }
    for binary do
        printf '%s\n' "$binary"
        inspect_elf "$binary"
    done
    echo 'ELF inspection only. No target programs executed.'
    exit 0
fi
test "$#" -eq 0 || { echo 'Usage: sh tests/portable.sh [--inspect-elf ELF ...]' >&2; exit 2; }
cd "$root"
uname -sm
file build/bffmpeg build/bffprobe
case "$(uname -s)" in
    Darwin) otool -L build/bffmpeg build/bffprobe ;;
    Linux)
        inspect_elf build/bffmpeg
        inspect_elf build/bffprobe
        ;;
    *) echo 'Expected a macOS or Linux host' >&2; exit 2 ;;
esac
for suite in probe remux map extras; do
    sh "tests/$suite.sh"
done
echo 'PASS portable probe, remux, track selection and chapter checks'
