# Matroska writer provenance

[Upstream package](https://github.com/supamakers/convert.sh/tree/68eb0871555118d1e087e505a23b6914de62b9f8/vendor/mkvwrite) · [convert.sh notice](../../notices/convert.sh-MIT.txt) · [Bloodmpeg notice](../../notices/Bloodmpeg-MIT.txt)

Imported from convert.sh commit `68eb0871555118d1e087e505a23b6914de62b9f8`.
The original Blood package digest was `blake3:074913a8e22ce23aebba506ede3e106f0b84dbefd77cda65eb1949719d6cef25`.
The manifest retains its empty capabilities and its original Bloodmpeg `avchead` dependency at `f1d9c8c057e4ca782f37001e9663264dd3584112`.

The [blob list](upstream.blobs) records the manifest and all three original source files.
Only [tracks.blood](src/tracks.blood) differs. The [patch](prepare.diff) forwards optional `Extras` into the existing planner.
The default remains empty. This keeps cluster-at-a-time emission available for files with metadata without collecting all packets in memory.

For explicit non-key video durations, the adapter checks the previous packet in decode order on the same track.
`FrameInfo.needs_ms` is signed. It holds the current presentation timestamp minus the previous one, with a nonzero magnitude up to 30,000 milliseconds.
The existing serializer emits BlockDuration and the signed inverse as ReferenceBlock.
A positive wire reference names a packet already decoded but presented later.
This follows [FFmpeg 9.1](https://github.com/FFmpeg/FFmpeg/blob/74e4393595cf2b5857f0da925c4e0dd74ea306e5/libavformat/matroskaenc.c#L3018-L3023).
The [timing mapper](../../pkg/remux/video_time.blood) uses adjacent sorted presentation times for variable-rate tracks with composition offsets.
See [FFmpeg's MOV timing behavior](https://github.com/FFmpeg/FFmpeg/blob/74e4393595cf2b5857f0da925c4e0dd74ea306e5/libavformat/mov.c#L5318-L5400).
[Native tests](../../pkg/remux/video_time_tests.blood) check signed widths and invalid references.
The [profile harness](../../tests/remux_profiles.sh) compares reordered packets and decoded frames against an independent control.

Run `sh vendor/mkvwrite/verify.sh` from the project root. The check verifies the adapted blob, reverses the patch on stdout and compares the upstream blob IDs.
To reproduce the change, apply `git apply vendor/mkvwrite/prepare.diff` to an unmodified import in a scratch copy.
Keep both MIT notices. Review the pin, blob list, patch and adapted blob hash together on upgrades.
Return to a direct Git dependency when an upstream package supports this interface and passes the integration suite.
