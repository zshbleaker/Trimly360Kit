# Rendering

How a frame is made, how to colour it, and how much memory it takes.

## The order

For every frame:

1. The lens frames are stitched, in the working space of the Core Image context.
2. A still or export (`supersamples`) is first rendered larger where the source is
   finer than the output, and scaled down to the output's size.
3. Your ``SphericalRenderConfiguration/process`` step runs on that picture.
4. The output buffer is tagged with
   ``SphericalRenderConfiguration/colorProperties``, and the picture is rendered
   into it in the colour space those tags describe.

So `process` works at the size of the output and never sees its tags.

## Colour and HDR

Without a configuration the output keeps the colour of the source. An HLG or PQ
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

It goes in the `configuration` argument of a composition or a still. The context
needs a linear working space with extended range, half-float precision, and at
least the memory target of the budget. Share it between compositions.

## Memory

Every output pixel may look anywhere on the sphere, so a render needs each lens
picture whole in memory, in half-float: two 3840 × 3840 lenses are 225 MiB.
Core Image refuses a render that is above the limit of its context, and
`CIContext.render(_:to:CVPixelBuffer)` drops the error and leaves the buffer as
it was. The default limit of an Apple TV is 128 MB, so every frame of such a file
comes out black there, with no error. That is why the context needs
``SphericalRenderBudget/memoryTargetMegabytes``. The default configuration sets
it.
