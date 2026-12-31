# MP4 reader provenance

[Bloodmpeg source](https://github.com/HarjjotSinghh/bloodmpeg/tree/3921a51d828e435ba210f714602b449baa9624d8/mp4read) · [MIT notice](../../notices/Bloodmpeg-MIT.txt)

Imported the seven production Blood files and manifest from commit `3921a51d828e435ba210f714602b449baa9624d8`.
The original package digest was `blake3:a46d24b1d5cc09c1be14f32c0dccfba0a035213db7c4f9a543f584c31ef63be2`.
External fixture suites remain upstream.

## Local changes

The [manifest patch](manifest.diff) grants only filesystem access.
The [reader patch](chapters.diff) retains text tracks referenced by `tref/chap` in `TrackFile.chapter_tracks`.
It reuses the [upstream track index](https://github.com/HarjjotSinghh/bloodmpeg/blob/3921a51d828e435ba210f714602b449baa9624d8/mp4read/src/tracks.blood#L275-L346) and keeps these tracks separate from selectable subtitles, even after `TrackFile.join()`.
The same patch marks the small `TrackPlace` value as copyable and renames a shadowed loop binding for Blood 0.0.28 lint.

The [remux adapter](../../pkg/remux/chapters.blood) reads the indexed samples only when Nero chapter marks are absent.
It follows [Bloodmpeg's timed-text loading](https://github.com/HarjjotSinghh/bloodmpeg/blob/3921a51d828e435ba210f714602b449baa9624d8/app/subs_tracks.blood#L157-L187), using the existing identity-checked file accessor and shared text-length parser.
It accepts one text or tx3g track, at most 10,000 marks and 64 MiB of selected source packets.
UTF-8 and BOM-marked UTF-16 titles become 100 ns marks for the existing Matroska metadata mapper.
Malformed auxiliary track tables can still be omitted by the upstream index. Fragmented chapter tracks remain unqualified.

The official package search yielded no MP4 or chapter package.
[Bobine's MP4 chapter parser](https://github.com/nuggocto/bobine/blob/dafcd85ee3a8d8ac0d52c118b6efaa9433914162/demux/mp4/chapters.blood) reads Nero marks.
The imported index already serves stream copy, inspection and decoding.

## Verification and updates

Run `sh vendor/mp4read/verify.sh` from the project root.
The script checks the exact file list and both adapted blobs. It reverses each patch on stdout and checks [upstream Git blob IDs](upstream.blobs).
To reproduce in an isolated copy, restore the pinned manifest and sources under this path, then run the following commands.

```sh
git apply vendor/mp4read/manifest.diff vendor/mp4read/chapters.diff
sh vendor/mp4read/verify.sh
```

[Native tests](../../pkg/remux/chapters_tests.blood) exercise chapter precedence, edits, title encoding, malformed samples and track isolation.
[Independent fixtures](../../tests/extras.sh) compare Nero and QuickTime-only metadata, packet hashes and decoded frames after seeking.
Review the pin, both patches, hashes, capability grant and notice together on upgrades.
Return to a direct dependency when upstream exposes the referenced chapter index and passes the same tests.
