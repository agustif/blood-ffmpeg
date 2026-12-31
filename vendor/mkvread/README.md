# Bloodmpeg reader provenance

[Upstream source](https://github.com/HarjjotSinghh/bloodmpeg/tree/3921a51d828e435ba210f714602b449baa9624d8/mkvread/src) · [MIT notice](../../notices/Bloodmpeg-MIT.txt)

Imported all five production files and the general demuxer tests verbatim. Check the original Git blob IDs with `make provenance`.
The [hash list](upstream.blobs) covers these six files.

The test helpers come from upstream `mkvread_tests.blood` lines 117–132, 246–247 and 250–263 under the original namespace.
The separate FFmpeg fixture suites for the specialized reader and index stay upstream.
The local [interoperability suite](../../tests/interop.sh) exercises the general reader through the shipped CLI.

The local manifest declares filesystem access and explicitly pins its `mp4read` dependency with the same capability.
The upstream dependency edge lacks that grant on Blood 0.0.28. The [MP4 dependency](../mp4read/README.md) is now also imported locally.
Do not edit these algorithms locally. Review upstream changes and update the pin, tests, blob list and notice together.
