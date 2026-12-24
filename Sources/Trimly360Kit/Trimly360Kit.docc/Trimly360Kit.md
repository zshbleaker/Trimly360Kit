# ``Trimly360Kit``

Read, understand and stitch 360° video files.

## Overview

A 360° file holds two fisheye pictures, six cube faces in two tracks, or one
equirectangular picture that someone stitched already. The library finds out
which (``SphericalLayout``), reads how the camera moved
(``SphericalMotionData``), and draws the picture (``SphericalComposition``).

The first two parts need no decoder and no GPU. A demuxer of your own, or a file
on a server, is enough for them.

```swift
/// A thumbnail of the front of a 360° video; nil for any other file.
func frontThumbnail(of url: URL) async throws -> CGImage? {
    let video = try await SphericalVideo.open(url)
    guard let layout = video.inspection.layout else { return nil }
    let asset = AVURLAsset(url: url, options: SphericalAssetProbe.assetOptions(pathExtension: url.pathExtension))
    return try await SphericalStillComposition.frontThumbnail(
        from: asset, layout: layout, maximumSize: CGSize(width: 512, height: 288)
    )
}
```

## Topics

### Articles

- <doc:ReadingFiles>
- <doc:Geometry>
- <doc:Playing>
- <doc:Rendering>
- <doc:Tags>

### Reading

- ``SphericalVideo``
- ``SphericalAssetProbe``
- ``SphericalProbeRequest``
- ``SphericalInspection``
- ``SphericalProbeOutcome``
- ``SphericalByteSource``
- ``LocalSphericalByteSource``
- ``SphericalDataSource``
- ``SphericalCameraCalibrationStore``

### Layouts and geometry

- ``SphericalLayout``
- ``LensCalibration``
- ``GoProEACGeometry``
- ``EquirectBounds``
- ``SphericalGeometry``
- ``SphericalSampler``

### Telemetry

- ``SphericalMotionReader``
- ``SphericalMotionData``
- ``SphericalMotionTrack``
- ``SphericalStabilization``
- ``SphericalMotionCorrection``

### Views

- ``SphericalView``
- ``SphericalViewPath``
- ``SphericalViewTimeline``
- ``LiveSphericalView``

### Drawing

- ``SphericalComposition``
- ``SphericalRenderConfiguration``
- ``SphericalStillComposition``
- ``SphericalPreviewPresenter``
- ``SphericalPreviewFrames``
- ``SphericalLookSession``

### Metadata boxes and cameras

- ``SphericalVideoMetadataReader``
- ``SphericalVideoMetadataWriter``
- ``CameraBody``
- ``CameraRecording``
