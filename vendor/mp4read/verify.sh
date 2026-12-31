#!/bin/sh
# Recover upstream blobs on stdout. Keep the checkout immutable during verification.
set -eu
export LC_ALL=C
dir=vendor/mp4read
set -- "$dir/package.blood" "$dir"/src/*.blood
while read -r hash file; do
    test "$file" = "${1:-}" || { echo "Unexpected MP4 import entry $file" >&2; exit 1; }
    shift
    actual=$(git hash-object "$file")
    case "$file" in
        "$dir/package.blood") adapted=5b6db9673ac47d2933f460899a41559369beb625; delta=manifest.diff ;;
        "$dir/src/tracks.blood") adapted=f670040632157d2b67b8706ef20010b76c335b96; delta=chapters.diff ;;
        *) adapted=$hash; delta= ;;
    esac
    test "$actual" = "$adapted" || { echo "Changed MP4 source $file" >&2; exit 1; }
    if test -n "$delta"; then
        actual=$(patch -R -f -F 0 -s -r /dev/null -o - "$file" < "$dir/$delta" | git hash-object --stdin)
    fi
    test "$actual" = "$hash" || { echo "Cannot recover upstream $file" >&2; exit 1; }
done < "$dir/upstream.blobs"
test "$#" -eq 0 || { echo "Missing MP4 provenance for $1" >&2; exit 1; }
