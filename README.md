# Trimly360Kit

A Swift library for 360° video files: what a file holds, how its lenses and
pictures are laid out, the camera's attitude, and the stitched picture itself,
for playing, exporting and thumbnails. An app that indexes, plays or renders such
files with code of its own can use the facts and the maths alone.

**Status: in development.** Nothing is released. Probing, the file formats, the
geometry, the telemetry, stitching, previews and look gestures are here; an
example and a guide are not yet. Names and behaviour may change.

## Platforms

iOS, macOS, tvOS and visionOS 26 or later, with a Swift 6.2 toolchain or later.
Tests run on macOS; the other platforms are only compiled.

The package has no third-party dependencies and brings its own privacy manifest.

## Credits and license

The readers and the lens maths build on [raw360-formats](https://github.com/freeKC/raw360-formats) by FreeKC, and
through it on max2-reframe-resolve, OSVplat and GyroView.

MIT, see [`LICENSE`](LICENSE). The notices of those projects are in
[`THIRD_PARTY_NOTICES.md`](THIRD_PARTY_NOTICES.md).

This project is not affiliated with or endorsed by any camera maker. Insta360, DJI, Osmo and GoPro are trademarks of
their owners.
