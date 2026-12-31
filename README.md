# Blood FFmpeg

[Download v0.1.0](https://github.com/agustif/blood-ffmpeg/releases/tag/v0.1.0) · [Verification](#verification) · [MIT license](LICENSE)

Two command-line tools for working with local media, written in [Blood](https://github.com/anomalyco/blood).
Use `bffmpeg` to copy tracks, extract raw video and audio, convert images and encode lossless Matroska files.
Use `bffprobe` to inspect media by signature and print JSON.

This independent project implements a subset of FFmpeg-style commands. It has no affiliation with the FFmpeg project.
Both tools run without FFmpeg installed. Use this early release with trusted files and keep your originals.

## Install on Apple Silicon

The archive contains both executables for macOS 15 or later on ARM64. It uses ad-hoc signatures and has no Apple notarization.
You can also [build from source](#build-from-source).

```sh
base=https://github.com/agustif/blood-ffmpeg/releases/download/v0.1.0
curl -fLO "$base/blood-ffmpeg-0.1.0-macos-arm64.tar.gz"
curl -fLO "$base/SHA256SUMS"
shasum -a 256 -c SHA256SUMS &&
  tar -xzf blood-ffmpeg-0.1.0-macos-arm64.tar.gz
```

From the extracted folder, use `./bin/bffmpeg` and `./bin/bffprobe` directly or add its `bin` directory to your PATH.

```sh
export PATH="$PWD/blood-ffmpeg-0.1.0-macos-arm64/bin:$PATH"
bffmpeg --version
bffprobe --version
```

## Quick start

Use an existing H.264 MP4, optionally with AAC-LC audio. Choose a new output name.

```sh
bffprobe movie.mp4
bffmpeg -i movie.mp4 -c copy movie.mkv
bffprobe movie.mkv
```

The probe recognizes MKV, WebM, MP4, MOV, M4A, WAV, FLAC, PNG and JPEG.
Its JSON summarizes the stored index. It does not expose the full ffprobe schema.
Reader selection inspects up to 512 bytes, then the selected reader validates the input.

## Supported commands

### Copy compressed tracks

```sh
bffmpeg -i movie.mp4 -c copy movie.mkv
bffmpeg -i multilingual.mp4 -map 0:v:0 -map 0:a:1 -c copy selected.mkv
bffmpeg -i movie.mp4 -map 0:a -c copy audio.mkv
```

Stream copy accepts H.264 avc1 and AAC-LC tracks in MP4 and supported MOV files.
Without maps the input needs one enabled video track and at most one enabled audio track.
Repeat `-map` to select and reorder up to 64 tracks. Typed indexes are zero-based. Use `0:v:0` for the first video.
`0:a` selects all indexed audio. `0` and `0:N` refer to the indexed A/V list. Prefer typed selectors when other streams exist.
Unknown handlers and some fragmented auxiliary tracks can disappear during indexing.
Supported metadata includes track titles, languages, rotation, common text tags, Nero chapters and one referenced QuickTime chapter track.
Use `-map 0:s` for plain UTF-8 tx3g subtitles. Matroska receives S_TEXT/UTF8 cues. Styles and attachments remain unsupported. Keep the original file.

### Decode to raw files

```sh
bffmpeg -i movie.mp4 -an -f rawvideo frames.yuv
bffmpeg -i soundtrack.m4a -vn -f s16le samples.pcm
```

Extraction requires exactly one enabled track of the requested type, with no other track of that type.
AVC output is progressive 8-bit YUV420P in presentation order. AAC-LC output is mono or stereo PCM16 at the original rate.
These files have no headers. Retain the source dimensions, rate and channel count. Rotated AVC inputs are refused.
Only the fixed 48 kHz stereo profile can feed the current raw audio encoder directly.

### Lossless round trip and processing

```sh
bffmpeg -s 640x360 -r 25 -i frames.yuv -i stereo.pcm result.mkv
bffmpeg -i result.mkv -an -f rawvideo restored.yuv
bffmpeg -i result.mkv -vn -f s16le restored.pcm
bffmpeg -i source.wav lossless.flac
bffmpeg -i source.wav -ar 44100 converted.wav
bffmpeg -i picture.png -vf scale=320:180 small.jpg
bffmpeg -framerate 25 -i 'frame%03d.png' -vf scale=320:180 sequence.mkv
bffmpeg -i movie.mp4 -an -vf scale=320:180 -r 25 -c:v ffv1 scaled.mkv
```

MKV extraction supports FFV1 v3 YUV420P, progressive AVC, 16-bit mono/stereo FLAC and AAC-LC.
WAV and FLAC conversions accept supported 16/24-bit integer layouts through eight channels and 32-bit mono or stereo.
Resampling accepts 16-bit mono or stereo. Headerless PCM input remains fixed at 48 kHz stereo.

PNG and JPEG sequences start at 0 or 1. Use contiguous filenames of constant geometry.
The video-only transcoder preserves the picture count and assigns the requested frame rate. This can change playback duration.
Scaling uses Lanczos and a limited-range BT.601 RGB conversion. Identity dimensions bypass conversion.
Allow temporary disk space for decoded frames, encoded packets and the staged output.


### Raw inputs

Raw video is tightly packed 8-bit YUV420P with even dimensions from 16 to 4096.
Audio input is interleaved stereo signed 16-bit little-endian PCM at 48 kHz.
Video and audio start at zero. Each runs to its own end. The writer emits intra-only FFV1 v3 with optional FLAC.
Use new output paths on a filesystem supporting hard links. Raw video encoding reads one frame at a time.
It stores compressed packets in an anonymous file beside the destination. Allow space for both packets and MKV output.
Both Matroska paths keep an index of up to 1,999,999 packets. Standalone FLAC operations retain a 256 MiB in-memory limit.

## Build from source

Use [Blood 0.0.28](https://github.com/anomalyco/blood/releases/tag/v0.0.28), Git, Make and Xcode Command Line Tools on macOS.
Place `blood` on your PATH or export `BLOOD` as its absolute path.

```sh
git clone https://github.com/agustif/blood-ffmpeg.git
cd blood-ffmpeg
export BLOOD="${BLOOD:-$(command -v blood)}"
export BLOOD_CC=/usr/bin/clang
"$BLOOD" pkg fetch
make build smoke
./build/bffmpeg --help
```

The workspace pins the compiler and fetched packages. The [third-party notices](notices/README.md) identify the original projects and local adaptations.

## Verification

| Command | What it checks |
|---|---|
| `make check test` | Compiler checks, lint and native tests |
| `make smoke` | Native FFV1 and FLAC round trip without external media tools |
| `make verify` | Provenance, native tests, interop, failure handling and three synthetic FATE replays |
| `make streaming` | A raw video larger than 256 MiB, seeking, memory use and reproducibility |
| `make perf` | Memory and runtime scaling on synthetic workloads |
| `make package` | Apple Silicon archive, version, linkage, signature, SHA-256 and unpacked smoke checks |

The full reference suites use macOS, Bash, jq, Git, patch, lsof, otool and FFmpeg/ffprobe 9.1 with libx264 and libvpx.
The [FATE replay](tests/fate.sh) reproduces three synthetic [FFmpeg MOV test recipes](https://github.com/FFmpeg/FFmpeg/blob/74e4393595cf2b5857f0da925c4e0dd74ea306e5/tests/fate/mov.mak).
The complete upstream test suite is outside this release.
Tests print their evidence directories under `BFFMPEG_TEST_ROOT` or the system temporary directory.

New output files require hard-link support. Interrupts are checked before writing and linking.
A forced kill can strand a private staging file. Verify the destination before retrying.

## Credits and license

Built with [Blood](https://github.com/anomalyco/blood), [Bloodmpeg](https://github.com/HarjjotSinghh/bloodmpeg) and [convert.sh](https://github.com/supamakers/convert.sh).
Original code is available under the [MIT license](LICENSE). See [notices](notices/README.md) for third-party terms.
