#!/bin/bash
# Run from the repository root with make package.
set -euo pipefail
export LC_ALL=C COPYFILE_DISABLE=1
test "$(uname -sm)" = "Darwin arm64"
version=$(sed -n 's/^pub const VERSION: str = "\([0-9.]*\)"$/\1/p' pkg/media/version.blood)
[[ "$version" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]]
for manifest in apps/*/package.blood pkg/*/package.blood; do
    grep -Fqx "    version: \"$version\"" "$manifest" || { echo "Version mismatch in $manifest" >&2; exit 1; }
done
if [[ "${GITHUB_REF_TYPE:-}" = tag ]]; then test "$GITHUB_REF_NAME" = "v$version"; fi
name="blood-ffmpeg-$version-macos-arm64"
base="${BFFMPEG_TEST_ROOT:-${TMPDIR:-/tmp}}"
mkdir -p "$base" dist
stage=$(mktemp -d "$base/bff-package.XXXXXX")
trap 'rm -rf -- "$stage"' EXIT
dir="$stage/$name"
mkdir -p "$dir/bin" "$dir/notices/blood"
for tool in bffmpeg bffprobe; do
    bin="build/$tool"
    test "$("$bin" --version)" = "$tool $version"
    test "$(lipo -archs "$bin")" = arm64
    test "$(otool -L "$bin" | awk 'NR > 1 {print $1}')" = /usr/lib/libSystem.B.dylib
    codesign --verify --strict "$bin"
    install -m 755 "$bin" "$dir/bin/$tool"
done
cp README.md LICENSE "$dir/"
cp notices/*-MIT.txt notices/README.md "$dir/notices/"
cp notices/blood/{LICENSE,THIRD-PARTY-NOTICES.md,UNICODE-LICENSE.txt} "$dir/notices/blood/"
tar --no-xattrs --no-acls -czf "$stage/$name.tar.gz" -C "$stage" "$name"
mkdir "$stage/check"
tar -xzf "$stage/$name.tar.gz" -C "$stage/check"
bash tests/smoke.sh "$stage/check/$name/bin"
mv "$stage/$name.tar.gz" dist/
(cd dist && shasum -a 256 "$name.tar.gz" > SHA256SUMS && shasum -a 256 -c SHA256SUMS)
