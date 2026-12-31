# Release procedure

Use an Apple Silicon Mac with Blood 0.0.28, Xcode Command Line Tools and the reference programs in the README.
The workflow checks every push to main, version tag and pull request. It builds and tests the archive with read-only repository access.
Publication remains a separate maintainer action.

1. Update the version in the application and library manifests and in `pkg/media/version.blood`. Keep upstream versions unchanged.
2. Review source pins, vendor patches, notices and limitations. Commit the intended files. Start from a clean checkout of that commit.
3. Build and verify with the following commands. Use FFmpeg 9.1 for the reference fixtures.

```sh
export BLOOD_CPU=apple-m1
export BLOOD_CC=/usr/bin/clang
"$BLOOD" pkg fetch
BLOOD_NO_VERDICT_CACHE=1 make verify streaming perf package
(cd dist && shasum -a 256 -c SHA256SUMS)
```

4. Review the exact archive contents, checksum, release notes and commit. The executable version must match the tag.
5. Push an annotated version tag. Create a GitHub release for that existing tag with the matching tarball and `SHA256SUMS`.
6. Download both files anonymously. Check the digest, unpack into an empty directory and run `bash tests/smoke.sh /path/to/bin`.

The distribution uses linker ad-hoc signatures. It is not signed with an Apple Developer ID or notarized.
Only publish artifacts tested for the stated target.
