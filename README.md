# Trimly360Kit

A Swift library for the facts and the maths of 360° video files: what a file
holds, how its lenses and pictures are laid out, and the camera's attitude. It
is meant for apps that index, play or render such files with code of their own.

**Status: in development.** Nothing is released. Probing, the file formats, the
geometry, the telemetry and the one-call entry for a local file are here; an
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
