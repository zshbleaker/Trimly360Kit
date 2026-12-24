# Changelog

All notable changes to this package are described here. It follows
[Semantic Versioning](https://semver.org).

## [Unreleased]

### Added

- `SphericalVideo`: opens a local file by its URL, says whether it is a 360°
  video and loads its telemetry on request.
- `SphericalByteSource`, what the library reads a video file through, with a
  default for reading several ranges at once.
- `LocalSphericalByteSource` for a local file and `SphericalDataSource` for a
  file held in memory.
- `SphericalProbeRequest`: whether a file is a 360° video, and how it holds its
  picture (`SphericalLayout`) or why it cannot be used. For raw recordings of
  Insta360 (`.insv`), DJI Osmo 360 (`.osv`) and GoPro MAX (`.360`) cameras and
  for stitched equirectangular videos. `SphericalAssetProbe` makes the request
  from an `AVAsset`.
- `SphericalGeometry` and `SphericalSampler`: the rotations and regions of a
  layout, and where a direction of the sphere is in the video tracks.
- `SphericalMotionReader`: the camera's attitude and gravity over the recording,
  and the rotation that stabilizes or levels a frame.
- `SphericalVideoMetadataReader` and `SphericalVideoMetadataWriter` for the
  Spherical Video V1 and V2 boxes.
- `CameraBody` and the log profiles of DJI, GoPro and Insta360 recordings, and
  `DJIRecordingEdges` for recordings that a camera split into several files.
- `SphericalView`, `SphericalViewPath` and `SphericalViewTimeline`: where someone
  looks, over time and per clip, and `LiveSphericalView`, which holds it while a
  video plays and records a drag.
- `SphericalStabilization` and `SphericalMotionCorrection`: stabilization and
  horizon lock as settings, joined with a file's telemetry.
- `SphericalExportMode` and `SphericalRenderSpec`: what an export of a 360° video
  is written as, its sizes, and what it renders.
- `SphericalComposition`: stitches a 360° video on the GPU as an
  `AVVideoComposition`, for playing, exporting and reading frames.
  `SphericalRenderConfiguration` lets a caller decide the colour of the output and
  add a step of its own to every frame.
- `SphericalStillComposition`: thumbnails and stills, and `SphericalViewAtlas` for
  several views from one decode. `SphericalDecodeGate` limits how many run at once.
- `SphericalPreviewPresenter`, `SphericalPreviewFrames` and
  `SphericalPreviewOutput`: a preview that draws its frames when they are shown, so
  that a drag follows the finger.
- `sphericalLookGestures` for SwiftUI and `SphericalLookSession`: drag, pinch and
  scroll wheel turn and zoom the picture.
- `SphericalImmersivePicture` and the types beside it: a whole sphere around the
  viewer, for RealityKit.
- `SphericalLog`: messages for diagnostics, silent until a sink is set.
