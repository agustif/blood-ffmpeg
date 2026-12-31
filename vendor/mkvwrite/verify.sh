#!/bin/sh
# Run from the project root. Recover the preimage on stdout without touching the imported files.
set -eu
dir=vendor/mkvwrite
set -- "$dir/package.blood" "$dir"/src/*.blood
while read -r hash file; do
    test "$file" = "${1:-}" || { echo "Unexpected writer manifest entry $file" >&2; exit 1; }
    shift
    if test "$file" = "$dir/src/tracks.blood"; then
        test "$(git hash-object "$file")" = f805161d1b789662498b0b91a76fcdf85ac0a327 || {
            echo "Unexpected changes to adapted $file" >&2
            exit 1
        }
        actual=$(patch -R -f -F 0 -s -r /dev/null -o - "$file" < "$dir/prepare.diff" | git hash-object --stdin)
    else
        actual=$(git hash-object "$file")
    fi
    test "$actual" = "$hash" || { echo "Changed vendor source $file" >&2; exit 1; }
done < "$dir/upstream.blobs"
test "$#" -eq 0 || { echo "Missing writer provenance for $1" >&2; exit 1; }
