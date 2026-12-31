#!/bin/bash
# Test either the build directory or the bin directory unpacked from a release.
set -euo pipefail
bin="$(cd "${1:-build}" && pwd)"
base="${BFFMPEG_TEST_ROOT:-${TMPDIR:-/tmp}}"
mkdir -p "$base"
work="$(mktemp -d "$base/bff-smoke.XXXXXX")"
trap 'rm -rf -- "$work"' EXIT
cd "$work"
version="$(PATH=/nonexistent "$bin/bffmpeg" --version)"
[[ "$version" = "bffmpeg "* ]]
test "$(PATH=/nonexistent "$bin/bffprobe" --version)" = "bffprobe ${version#bffmpeg }"
# Three 16x16 YUV420P frames plus a partial stereo PCM block.
dd if=/dev/zero of=in.yuv bs=384 count=3 2>/dev/null
dd if=/dev/zero of=in.pcm bs=4 count=1025 2>/dev/null
PATH=/nonexistent "$bin/bffmpeg" -s 16x16 -r 25 -i in.yuv -i in.pcm sample.mkv
PATH=/nonexistent "$bin/bffprobe" sample.mkv > probe.json
grep -q 'V_FFV1' probe.json
grep -q 'A_FLAC' probe.json
PATH=/nonexistent "$bin/bffmpeg" -i sample.mkv -an -f rawvideo out.yuv
PATH=/nonexistent "$bin/bffmpeg" -i sample.mkv -vn -f s16le out.pcm
cmp in.yuv out.yuv
cmp in.pcm out.pcm
echo "PASS $version and bffprobe, native MKV lossless round trip"
