# Adopted code

| Source | Scope | Notice |
|---|---|---|
| [Anomaly Blood](https://github.com/anomalyco/blood/tree/c3b7430d145ebedb7248e0b92a86780d14c8c211) | Standard library, FFV1, FLAC, audio, image, timeline | [MIT](Blood-MIT.txt) |
| [Bloodmpeg](https://github.com/HarjjotSinghh/bloodmpeg/tree/3921a51d828e435ba210f714602b449baa9624d8) | Readers, sound, writer, AVC helpers and adapted stream-copy metadata and timing code | [MIT](Bloodmpeg-MIT.txt) |
| [Bloodmpeg codecs](https://github.com/HarjjotSinghh/bloodmpeg/tree/f1d9c8c057e4ca782f37001e9663264dd3584112) | AVC, AAC and supporting packages | [MIT](Bloodmpeg-MIT.txt) |
| [convert.sh](https://github.com/supamakers/convert.sh/tree/68eb0871555118d1e087e505a23b6914de62b9f8/vendor/mkvwrite) | Pure writer adaptation, rotation and remux logic | [MIT](convert.sh-MIT.txt) |

See [package.lock](../package.lock), [MP4 reader](../vendor/mp4read/README.md), [Matroska reader](../vendor/mkvread/README.md) and [writer provenance](../vendor/mkvwrite/README.md) for precise revisions.

The [Blood runtime notices](blood/THIRD-PARTY-NOTICES.md), [Unicode terms](blood/UNICODE-LICENSE.txt) and [Blood license](blood/LICENSE) are included verbatim from Blood 0.0.28.
All three local imports retain their upstream license and provenance records. The package lock pins fetched source revisions and content hashes.
FFmpeg and ffprobe serve as independent verification tools. Neither executable nor its libraries are distributed in this release.
