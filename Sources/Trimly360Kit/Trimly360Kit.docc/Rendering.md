# Rendering

How a frame is made, how to write an export, how to colour it, and how much memory
it takes.

## The order

For every frame:

1. The lens frames are stitched, in the working space of the Core Image context.
2. A still or export is first rendered larger where the source is
   finer than the output, and scaled down to the output's size.
3. Your ``SphericalRenderConfiguration/process`` step runs on that picture.
4. The output buffer is tagged with
   ``SphericalRenderConfiguration/colorProperties``, and the picture is rendered
   into it in the colour space those tags describe.

So `process` works at the size of the output and never sees its tags.

## An export

A ``SphericalRenderSpec`` says what is written: the layout, the path of the view, the
``SphericalExportMode``, the stabilization and the telemetry for it.

A reframed mode has a shape, ``ReframedAspect``, and may have a resolution,
``ReframedResolution``. Both can be any within their bounds, such as 4:5 at a long
edge of 1350, and which ones you offer is your list. A frame keeps the vertical
extent that the view has in 16:9: a narrower one is its centre, a wider one shows
more to both sides. Without a resolution,
``SphericalExportMode/resolvingResolution(sphereWidth:among:)`` chooses the one
that suits the source.

Hand the spec over whole, and the composition is made for it, supersampled:

```swift
/// What an export writes, and the colour of its frames, which the settings of the
/// writer depend on.
func exportComposition(
    of asset: AVAsset, as spec: SphericalRenderSpec, clip: SphericalViewPath?, range: CMTimeRange
) async throws -> (asset: AVAsset, composition: AVVideoComposition, colour: SphericalRenderConfiguration) {
    let playable = try await SphericalComposition.playableAsset(from: asset, layout: spec.layout, audio: .exported)
    try await SphericalComposition.validateCoverage(of: playable, layout: spec.layout, in: range)
    let made = try await SphericalComposition.videoComposition(
        for: playable, rendering: spec, through: clip, exportTimeRange: range
    ) { timingTrack, budget in
        let colour = try await SphericalRenderConfiguration.sourceColor(timingTrack, budget)
        return (configuration: colour, context: colour)
    }
    return (playable, made.composition, made.context)
}
```

``SphericalComposition/videoComposition(for:rendering:through:exportTimeRange:renderSize:configuring:)``
has no default for the range and the colour, because an export that forgets one of
them still runs: without a range a lens whose frames are missing is drawn black
instead of failing the export. What your closure returns as `context` comes back
beside the composition: the grade it chose, its pixel format, or nothing (`()`).

- If ``SphericalRenderSpec/awaitsMotionData`` is true, read the telemetry first and
  set ``SphericalRenderSpec/motionData``.
- For a still that looks like the export, use ``SphericalRenderSpec/forScreenshot``,
  a ``SphericalViewPath`` of its one view, no range, and `audio: .none` for the asset.
- If ``SphericalRenderSpec/writesProjection`` is true, the file has to be tagged:
  <doc:Tags>.

## Colour and HDR

Every composition and still asks for a `configuration`.
``SphericalRenderConfiguration/sourceColor`` keeps the colour of the source. An HLG or PQ
source stays HDR; an untagged BT.2020 source is taken as HLG. A 10-bit source is
rendered in half-float. A log recording keeps its encoding and its tags: nil
`colorProperties` keeps those of the lens frame, and nothing else would.

For an SDR output, AVFoundation tone-maps HDR sources before the stitch. Only an
output with `isHDR` gets them as they are. ``SphericalStillComposition`` makes
thumbnails in SDR.

## A lookup table

A ``SphericalRenderConfiguration/Provider`` is asked once, before the first frame.
This one puts a cube on every frame:

```swift
/// A configuration that puts a lookup table on every frame. `cube` holds
/// `size³` RGBA floats, red changing fastest.
func graded(cube: Data, size: Int) -> SphericalRenderConfiguration.Provider {
    { _, budget in
        guard let video = CGColorSpace(name: CGColorSpace.coreMedia709),
              let linear = CGColorSpace(name: CGColorSpace.extendedLinearSRGB)
        else { throw CocoaError(.featureUnsupported) }
        // Keep one context for each memory target in an app: it is expensive to make.
        let context = CIContext(options: [
            .workingColorSpace: linear,
            .workingFormat: CIFormat.RGBAh,
            .cacheIntermediates: false,
            .memoryTarget: budget.memoryTargetMegabytes,
        ])
        return SphericalRenderConfiguration(
            colorProperties: [
                AVVideoColorPrimariesKey: AVVideoColorPrimaries_ITU_R_709_2,
                AVVideoTransferFunctionKey: AVVideoTransferFunction_ITU_R_709_2,
                AVVideoYCbCrMatrixKey: AVVideoYCbCrMatrix_ITU_R_709_2,
            ],
            isHDR: false, rendersHalfFloat: false, outputColorSpace: video, context: context,
            process: { picture, deliveredIn in
                let filter = CIFilter.colorCubeWithColorSpace()
                filter.inputImage = picture
                filter.cubeDimension = Float(size)
                filter.cubeData = cube
                // The table is indexed by the code values of the source.
                filter.colorSpace = deliveredIn ?? video
                return filter.outputImage ?? picture
            }
        )
    }
}
```

It goes in the `configuration` argument of a composition or a still; in the closure of
an export, call it with the track and the budget as `sourceColor` is called above. The
context
needs a linear working space with extended range, half-float precision, and at
least the memory target of the budget. Share it between compositions.

## Memory

Every output pixel may look anywhere on the sphere, so a render needs each lens
picture whole in memory, in half-float: two 3840 × 3840 lenses are 225 MiB.
Core Image refuses a render that is above the limit of its context, and
`CIContext.render(_:to:CVPixelBuffer)` drops the error and leaves the buffer as
it was. The default limit of an Apple TV is 128 MB, so every frame of such a file
comes out black there, with no error. That is why the context needs
``SphericalRenderBudget/memoryTargetMegabytes``.
``SphericalRenderConfiguration/sourceColor`` sets it.
