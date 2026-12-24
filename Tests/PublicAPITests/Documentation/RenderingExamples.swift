//
//  RenderingExamples.swift
//  PublicAPITests
//
//  The code of the README and the documentation that draws, word for word
//  (`DocumentationTests` compares them), and what it gives.
//

import AVFoundation
import CoreImage
import CoreImage.CIFilterBuiltins
import Foundation
import Testing
import Trimly360Kit

// MARK: - The examples

/// Turns the picture of a composition that reads `view`, and keeps it so.
func look(_ view: LiveSphericalView, to direction: SphericalView, at seconds: Double) {
    view.draft = .point(direction, on: view.editTarget(at: seconds), at: seconds)
    view.commitDraft()
}

#if !os(tvOS)
/// An item whose preview follows the finger. Keep `frames` and `liveView` as
/// long as the player, and use the same two for every item.
@MainActor
func previewItem(
    asset: AVAsset, layout: SphericalLayout, frames: SphericalPreviewFrames, liveView: LiveSphericalView
) async throws -> (item: AVPlayerItem, composition: AVVideoComposition) {
    let playable = try await SphericalComposition.playableAsset(from: asset, layout: layout)
    let composition = try await SphericalComposition.videoComposition(
        for: playable, layout: layout, liveView: liveView, previewFrames: frames,
        renderSize: SphericalComposition.previewRenderSize
    )
    let item = AVPlayerItem(asset: playable)
    item.videoComposition = composition
    // How the preview learns which composed frame is on screen.
    item.add(SphericalPreviewOutput.make())
    return (item, composition)
}

/// Draws the picture again after the view or the stabilization changed.
@MainActor
func redraw(frames: SphericalPreviewFrames, player: AVPlayer, composition: AVVideoComposition) {
    if frames.isPresenting {
        frames.noteViewChanged()
    } else if player.rate == 0 {
        // The object you made, not the one read back from the item: the item
        // ignores a composition equal to the one it has.
        player.currentItem?.videoComposition = composition
    }
}
#endif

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

// MARK: - What they give

struct RenderingExampleTests {
    @Test func theViewIsKept() {
        let view = LiveSphericalView()
        look(view, to: .right, at: 1)
        #expect(view.view(at: 5) == .right && view.draft == nil)
    }

    #if !os(tvOS)
    @Test(.enabled(if: canStitch, "This machine has no GPU that runs the stitch kernels."))
    @MainActor
    func anItemForAPreview() async throws {
        let video = PaintedVideo.sphere
        let layout = try video.layout()
        try await video.withAsset { @MainActor asset in
            let frames = SphericalPreviewFrames()
            let made = try await previewItem(asset: asset, layout: layout, frames: frames, liveView: LiveSphericalView())
            #expect(made.item.outputs.contains { $0 is SphericalPreviewOutput })
            let player = AVPlayer(playerItem: made.item)
            redraw(frames: frames, player: player, composition: made.composition)
            #expect(player.currentItem?.videoComposition != nil)
        }
    }
    #endif

    /// A table that turns every colour red.
    @Test(.enabled(if: canStitch, "This machine has no GPU that runs the stitch kernels."))
    func aLookupTable() async throws {
        let size = 2
        let red: [Float] = [1, 0, 0, 1]
        let values: [Float] = Array([[Float]](repeating: red, count: size * size * size).joined())
        let cube = values.withUnsafeBufferPointer { Data(buffer: $0) }
        let video = PaintedVideo.sphere
        let layout = try video.layout()
        let shown = try await video.withAsset { asset in
            try middle(of: try await SphericalStillComposition.frontThumbnail(
                from: asset, layout: layout, maximumSize: CGSize(width: 64, height: 36),
                configuration: graded(cube: cube, size: size)
            ))
        }
        #expect(shown.x > 240 && shown.y < 15 && shown.z < 15, "\(shown)")
    }
}
