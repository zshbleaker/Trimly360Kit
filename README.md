# Trimly360Kit

A Swift library for 360° video files on Apple platforms. It says what a file
holds and how its lenses are laid out, reads the camera's attitude, and stitches
the picture on the GPU for playing, exporting and thumbnails.

## Thirty seconds

```swift
/// A thumbnail of the front of a 360° video; nil for any other file.
func frontThumbnail(of url: URL) async throws -> CGImage? {
    let video = try await SphericalVideo.open(url, keepingAsset: true)
    guard let layout = video.inspection.layout, let asset = video.asset else { return nil }
    return try await SphericalStillComposition.frontThumbnail(
        from: asset, layout: layout, maximumSize: CGSize(width: 512, height: 288),
        configuration: SphericalRenderConfiguration.sourceColor
    )
}
```

`SphericalVideo.open` reads a bounded part of the file and decodes nothing. It
says whether the file is a 360° video, and when it cannot be shown, why
(`video.inspection.outcome`). With `keepingAsset: true`, `video.asset` is the file it
opened, ready to play or to make stills of; the file then stays open as long as the
value or the asset is in use. An app that renders such files with code of its own
needs no asset, and uses the facts and the maths alone.

[`Examples/VideoInspector`](Examples/VideoInspector/README.md) is a small app for
macOS and iOS that shows all of it.

## Products

[TrimlyMediaKit](https://github.com/zshbleaker/TrimlyMediaKit) is a package of its
own, and the base of this one. It reads container bytes, MP4 boxes, camera
bodies, colour profiles, DJI recording boundaries, video colour and frame timing,
and can be used alone. Its `MediaByteSource` is what this library reads through,
and its `MediaRenderContext` is the Core Image context that colour and stitching
share.

`Trimly360Kit` adds lens calibration, layout, motion, projection tags,
stitching and preview. Add both packages when you use the byte-level API.
Xcode chooses the linkage of the media product. Let it embed it once when
several frameworks share it.

## Installation

With SwiftPM, in `Package.swift`:

```swift
platforms: [.macOS(.v26), .iOS(.v26)],  // and .tvOS(.v26), .visionOS(.v26)
dependencies: [
    .package(url: "https://github.com/zshbleaker/Trimly360Kit", from: "2.4.2"),
    .package(url: "https://github.com/zshbleaker/TrimlyMediaKit", from: "1.4.0"),
],
targets: [
    .target(name: "MyTarget", dependencies: [
        .product(name: "Trimly360Kit", package: "Trimly360Kit"),
        .product(name: "TrimlyMediaKit", package: "TrimlyMediaKit"),
    ]),
]
```

In Xcode: File > Add Package Dependencies, enter
`https://github.com/zshbleaker/Trimly360Kit`, keep the rule Up to Next Major
Version from 2.3.0, and add the `Trimly360Kit` product to your target. Add
`https://github.com/zshbleaker/TrimlyMediaKit` the same way, for the files that
`import TrimlyMediaKit`.

The examples here need `import AVFoundation`, `import TrimlyMediaKit` and `import Trimly360Kit`.

The 360 product is a dynamic library. In an app with extensions, **link it
everywhere and embed it once**:

- Add the product to every target that imports it.
- The app embeds `Trimly360Kit.framework` (Frameworks, Libraries, and Embedded
  Content). Check that it is in the built app: a library that is only linked
  makes the app fail at launch.
- Extensions do not embed it. They find the app's copy through their runpath:
  `@executable_path/../../Frameworks` on iOS,
  `@executable_path/../../../../Frameworks` on macOS.

The package brings its own privacy manifest.

## Playing and thumbnails

A composition stitches the video, so `AVPlayer`, `AVAssetReader`,
`AVAssetImageGenerator` and `AVAssetExportSession` work with it. `AVPlayerItem`
is made on the main actor, so run these lines there. `sourceColor` keeps the colour of
the source; a configuration of your own can grade the picture:

For a filmstrip, `AVAssetImageGenerator` can ignore both time tolerances
when rendering a composition. Use `await SphericalKeyframeTimes.prepareResolver(track:maximumOffset:)`
with a lens track and the largest allowed shift in seconds. Apply the returned
function to each requested time off the main thread. It targets the middle
of the key frame’s display interval so rounding cannot select the previous
frame. Keep exact requests unchanged. The synchronous resolver works in media time.

```swift
let playable = try await SphericalComposition.playableAsset(from: asset, layout: layout)
let view = LiveSphericalView()
let composition = try await SphericalComposition.videoComposition(
    for: playable, layout: layout, liveView: view,
    renderSize: SphericalComposition.previewRenderSize, configuration: SphericalRenderConfiguration.sourceColor
)
let item = AVPlayerItem(asset: playable)
item.videoComposition = composition

let thumbnail = try await SphericalStillComposition.frontThumbnail(
    from: asset, layout: layout, maximumSize: CGSize(width: 512, height: 288),
    configuration: SphericalRenderConfiguration.sourceColor
)
```

The view is read again for every frame, so turning the picture needs no new
composition:

```swift
/// Turns the picture of a composition that reads `view`, and keeps it so.
func look(_ view: LiveSphericalView<Never>, to direction: SphericalView, at seconds: Double) {
    view.draft = .point(direction, on: view.editTarget(at: seconds), at: seconds)
    view.commitDraft()
}
```

`Never` is the id of the clips of this video, which has none. Clips that look their own
way have ids of your type: a player with them makes a `LiveSphericalView<Clip.ID>()`.

For a drag that follows the finger, add a `SphericalPreviewPresenter` and
`sphericalLookGestures`, over a player that is a `SphericalViewingPlayer`: see
[Playing](Sources/Trimly360Kit/Trimly360Kit.docc/Playing.md).

An export hands a `SphericalRenderSpec` to the composition instead: the layout, the
path of the view, the stabilization, and whether a flat video or the whole sphere is
written. See [Rendering](Sources/Trimly360Kit/Trimly360Kit.docc/Rendering.md).

A flat video has any shape from 1:4 to 4:1 (`ReframedAspect`) and any long edge
(`ReframedResolution`). The library names 16:9, 9:16 and square, and 1080p, 1440p
and 4K; which of them or others an app offers is its own list.

## A byte source of your own

The library reads the container through a `MediaByteSource`: a length and a
blocking read of a range. A file on a server is one:

```swift
/// A container that a server hands out in ranges. `fetch` is yours: it blocks
/// until it has the bytes, and throws when it cannot get them.
struct RemoteSource: MediaByteSource {
    let length: Int64
    let fetch: @Sendable (Range<Int64>) throws -> Data

    func read(at offset: Int64, count: Int) throws -> Data {
        guard offset >= 0, offset < length, count > 0 else { return Data() }
        return try fetch(offset..<min(length, offset + Int64(count)))
    }
}
```

With the video tracks from your own demuxer (or from
`SphericalAssetProbe.request`), ask for the verdict on a queue that may block:

```swift
func inspectOriginal(_ bytes: any MediaByteSource) throws -> SphericalInspection {
    let request = SphericalProbeRequest(
        pathExtension: "insv",
        videoTracks: [
            .init(id: 1, width: 3840, height: 3840),
            .init(id: 6, width: 3840, height: 3840)
        ]
    )
    return try request.inspect(reading: bytes)
}
```

## Platforms

iOS, macOS, tvOS and visionOS 26 or later, with a Swift 6.2 toolchain or later
(tested with Xcode 27.3). Tests run on macOS; the other platforms are only
compiled. tvOS has no preview presenter and no look gestures. The package has no
third-party dependencies.

## What it has been tried with

| Camera or file | How it was checked |
|---|---|
| Insta360 X5 `.insv` | real file |
| DJI Osmo 360 `.osv` | real file |
| GoPro MAX `.360` | real file |
| Insta360 X3 (both lenses side by side in one track), X4 `.insv` | synthetic tests |
| GoPro MAX 2 `.360` | synthetic tests |
| Equirectangular MP4 and MOV, whole or cropped, mono: Spherical Video V1 or V2 tags, or a declared projection | synthetic tests |
| Stereo packed in one frame, cube map, mesh projection (VR180) | recognised, not rendered |

"Real file" means one recording of that camera, on a Mac: probing, the
calibration or face geometry read from the file, telemetry and a stitched still. "Synthetic
tests" means files and bytes that the tests make up from the format as it is
documented; nothing from that camera has been run.

## Limits

- No photos (`.insp`, GoPro's `.36p`).
- One file holds a whole recording. A camera that writes one lens into each of
  two files is not supported.
- The file extension decides whose rules apply: `insv`, `osv` and `360` are raw
  recordings, `mp4`, `mov`, `m4v` and `qt` finished videos, and
  `SphericalVideo.open` looks at no other file. The content is not sniffed: a
  renamed raw file is not recognised.
- Lenses are blended by angle. There is no correction for parallax or for a
  difference in exposure.
- Stabilization turns the picture; it does not correct rolling shutter.
- Sound field (`SA3D`) audio is not decoded. Of an MV-HEVC stereo video only the
  base layer is shown.
- Apple platforms only, no Linux.

### Nominal calibration

An Insta360 keeps its lens parameters in the file. When they are missing, for
example after another tool rewrote the file, the library uses typical values of
the X3, and for an Osmo 360 without them typical values of that model. Seams can
then be off by some pixels. `LensCalibration.source` says `.nominal`; a caller
who needs measured values refuses it. For an Insta360, a caller can also pass a
`SphericalCameraCalibrationStore` to borrow those of another file of the same
camera.

## Documentation

The DocC catalog in [`Sources/Trimly360Kit/Trimly360Kit.docc`](Sources/Trimly360Kit/Trimly360Kit.docc):

- [Reading files](Sources/Trimly360Kit/Trimly360Kit.docc/ReadingFiles.md): outcomes, what is read, byte sources, caching, errors
- [Geometry and telemetry](Sources/Trimly360Kit/Trimly360Kit.docc/Geometry.md): coordinates, matrices, lens units, time
- [Playing](Sources/Trimly360Kit/Trimly360Kit.docc/Playing.md): compositions, previews, gestures, stills
- [Rendering](Sources/Trimly360Kit/Trimly360Kit.docc/Rendering.md): colour, HDR, a lookup table, memory
- [Writing tags](Sources/Trimly360Kit/Trimly360Kit.docc/Tags.md)

Also [CONTRIBUTING.md](CONTRIBUTING.md), [SECURITY.md](SECURITY.md) and
[CHANGELOG.md](CHANGELOG.md).

## Used in Trimly

[Trimly](https://apps.apple.com/app/id6773276396) uses this library throughout,
and the library continues to change with that app.

## Credits and license

The readers and the lens maths build on
[raw360-formats](https://github.com/freeKC/raw360-formats) by FreeKC, and
through it on [max2-reframe-resolve](https://github.com/Sean-McConnachie/max2-reframe-resolve),
[OSVplat](https://github.com/pgodlews/OSVplat) and
[GyroView](https://github.com/bubo-squared/GyroView).

MIT, see [`LICENSE`](LICENSE). The notices of those projects are in
[`THIRD_PARTY_NOTICES.md`](THIRD_PARTY_NOTICES.md).

This project is not affiliated with or endorsed by any camera maker. Insta360,
DJI, Osmo and GoPro are trademarks of their owners.
