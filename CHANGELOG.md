# Changelog

All notable changes to this package are described here. It follows
[Semantic Versioning](https://semver.org).

## [Unreleased]

What the same file gives now:

- Probe results (layout, calibration, camera body): unchanged.
- Telemetry (samples, clock origin, axes, fusion): unchanged.
- Default colour and frame timing: unchanged.

### Breaking changes

- `SphericalProbe.VideoTrack` is now `SphericalVideoTrack`, with the same members
  and the same encoded form: rename it where you write it.
- `SphericalProbe` is no longer public. The track type was all a caller could use of it.
- `SphericalComposition.videoComposition(for:layout:liveView:…)` is for playing only:
  `videoComposition(for:layout:liveView:previewFrames:renderSize:configuration:)`.
  `equirectangular`, `viewportTangentScale`, `supersamples` and `exportTimeRange` are
  gone from it: describe what you write with a `SphericalRenderSpec` and call
  `videoComposition(for:rendering:through:exportTimeRange:renderSize:configuring:)`,
  which always supersamples. `atlas` is gone too: use
  `SphericalStillComposition.stitch` with `SphericalFrameViews.atlas`.
- `configuration` is required, there and in `SphericalStillComposition.stitch` and
  `frontThumbnail`. Where you left it out or passed nil, pass
  `SphericalRenderConfiguration.sourceColor`.
- Clips are known by ids of your own type instead of `UUID`:
  - `LiveSphericalView` has a type parameter for it. `LiveSphericalView()` is one
    without clips, a `LiveSphericalView<Never>`; with clips write
    `LiveSphericalView<UUID>()`, or whatever identifies yours. The same goes for its
    `Timeline`, `Draft` and `Recording`.
  - `SphericalPathChanges` is `SphericalPathChanges<ClipID>`.
  - `SphericalLookPlayer`, `SphericalNonRecordingLookPlayer` and `SphericalViewingPlayer`
    have an associated type `ClipID`, which the compiler takes from the members you
    wrote. `SphericalLookContext` and `SphericalLookSession` are written as before; the
    player given to the context is a concrete type or `any SphericalLookPlayer<ClipID>`.
  - `SphericalFrameViews.timeline(_:)` takes a timeline with any ids, and does not keep
    them: the case holds a `SphericalViewTimeline<Int>`, whose ids are the places of the
    clips. Views that differ only in ids are equal now.
- `SphericalPreviewSource.liveView` is `any SphericalViewSource`. Keep the
  `LiveSphericalView` you made if you change it.

### Added

- `SphericalPreviewFrames.halvesLargeFisheyes`: whether the composition stitches large
  fisheye frames from halves of them while it draws the preview. tvOS always did, and
  it is the default there alone; now any slow device can.
- `SphericalViewSource`: a view and what steadies it, for each time. It is all that a
  composition and a preview ask of a view, so a type of your own can say where the
  picture looks. `LiveSphericalView` conforms, and is still the one that records a drag.

## [2.0.1] - 2026-12-25

What the same file gives now:

- Probe results (layout, calibration, camera body): unchanged.
- Telemetry (samples, clock origin, axes, fusion): unchanged.
- Default colour and frame timing: unchanged.

### Changed

- `TrimlyMediaKit` is now a package of its own,
  [zshbleaker/TrimlyMediaKit](https://github.com/zshbleaker/TrimlyMediaKit) 1.0.0, with the
  sources and the module name it had here in 2.0.0, and this package depends on it. Add that
  package where you imported the `TrimlyMediaKit` product from this one; the `import` lines
  do not change. This package accepts only the 1.0.x of it, because it uses symbols that are
  not API.

## [2.0.0] - 2026-12-25

- Probe results (layout, calibration, camera body): unchanged.
- Telemetry (samples, clock origin, axes, fusion): unchanged.
- Default colour and frame timing: unchanged.

### Breaking changes

- Add and import the independent `TrimlyMediaKit` product for camera profiles,
  `CameraBody`, `CameraRecording`, `DJIRecordingEdges`, `SensorWindow`,
  `RawSphericalFormat`, `TopLevelBox` and byte access.
- Use `MediaByteSource`, `MediaDataSource`, `MediaInputError` and
  `CameraFileExtensions` in place of the Spherical-prefixed names.
  `LocalSphericalByteSource` becomes `LocalMediaByteSource`.
- Use `MP4Container.topLevelBoxes`, `rewritableMoov` and `rewriteTail`.
  Catch `MP4ReadError` and `MP4WriteError` in place of `SphericalMotionReadError`
  and `SphericalMetadataWriteError`.
- The default configuration uses `VideoColorInfo`, `VideoTrackTiming` and
  `MediaRenderContext`. No LUT runtime is required.

## [1.1.0] - 2026-12-25

What the same file gives now:

- Probe results (layout, calibration, camera body): unchanged.
- Telemetry (samples, clock origin, axes, fusion): unchanged.
- Default colour and frame timing: unchanged.

### Added

- `SphericalVideo.open(_:keepingAsset:)` and `SphericalVideo.asset`: with
  `keepingAsset: true` a video with a layout has the asset it was probed through, for
  playing it, for stills and for an export, so that the file is not opened a second
  time. The file then stays open as long as the value or the asset is in use. By
  default no asset is kept and files are closed as before.
- `SphericalRenderConfiguration.sourceColor`: names what a composition or a still does
  without a configuration.
- `SphericalComposition.videoComposition(for:rendering:through:exportTimeRange:renderSize:configuring:)`:
  makes the composition of an export from its `SphericalRenderSpec`, and returns a
  value of the caller's, such as the grade it chose, beside it.
- `SphericalViewingPlayer`: a player that only shows a video conforms with four
  properties and gets the look gestures, redrawing and resetting.

## [1.0.0] - 2026-12-25

The first version.

### Reading files

- `SphericalVideo`: opens a local file, says whether it is a 360° video and why
  it cannot be shown, and loads its telemetry on request.
- `SphericalProbeRequest` and `SphericalAssetProbe`: the same from tracks and
  bytes of your own, for raw recordings of Insta360 (`.insv`), DJI Osmo 360
  (`.osv`) and GoPro MAX (`.360`) cameras and for stitched equirectangular videos.
- `SphericalByteSource`, with `LocalSphericalByteSource` and
  `SphericalDataSource`.
- `SphericalVideoMetadataReader` and `SphericalVideoMetadataWriter` for the
  Spherical Video V1 and V2 boxes.
- `CameraBody`, the log profiles of DJI, GoPro and Insta360 recordings, and
  `DJIRecordingEdges` for recordings that a camera split into several files.

### Geometry and telemetry

- `SphericalLayout`, `SphericalGeometry` and `SphericalSampler`: how a file holds
  its picture and where a direction of the sphere is in it.
- `SphericalMotionReader`: the camera's attitude and gravity over the recording,
  and `SphericalStabilization` with `SphericalMotionCorrection` for stabilization
  and horizon lock.

### Views and drawing

- `SphericalView`, `SphericalViewPath`, `SphericalViewTimeline` and
  `LiveSphericalView`: where someone looks, over time and per clip, held while a
  video plays.
- `SphericalComposition`: stitches on the GPU as an `AVVideoComposition`.
  `SphericalRenderConfiguration` decides colour and adds a step to every frame.
- `SphericalStillComposition`, `SphericalViewAtlas` and `SphericalDecodeGate` for
  thumbnails and stills.
- `SphericalPreviewPresenter`, `SphericalPreviewFrames` and
  `SphericalPreviewOutput`: a preview that follows the finger.
- `sphericalLookGestures`, `SphericalLookSession` with `SphericalLookPlayer` and
  `SphericalNonRecordingLookPlayer`, and `SphericalImmersivePicture` with the
  types beside it for visionOS.
- `SphericalExportMode` and `SphericalRenderSpec`: what an export is written as.
- `SphericalLog`: messages for diagnostics, silent until a sink is set.

### Also

- DocC documentation and the `VideoInspector` example.
- A privacy manifest.

### Requirements

- iOS, macOS, tvOS or visionOS 26 or later, a Swift 6.2 toolchain or later. Tests
  run on macOS only.

[2.0.0]: https://github.com/zshbleaker/Trimly360Kit/releases/tag/2.0.0
[1.1.0]: https://github.com/zshbleaker/Trimly360Kit/releases/tag/1.1.0
[1.0.0]: https://github.com/zshbleaker/Trimly360Kit/releases/tag/1.0.0
