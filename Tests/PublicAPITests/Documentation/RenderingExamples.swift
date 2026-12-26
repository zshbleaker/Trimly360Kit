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
import SwiftUI
import Testing
import Trimly360Kit

// MARK: - The examples

/// Turns the picture of a composition that reads `view`, and keeps it so.
func look(_ view: LiveSphericalView<Never>, to direction: SphericalView, at seconds: Double) {
    view.draft = .point(direction, on: view.editTarget(at: seconds), at: seconds)
    view.commitDraft()
}

#if !os(tvOS)
/// An item whose preview follows the finger. Keep `frames` and `liveView` as
/// long as the player, and use the same two for every item.
@MainActor
func previewItem(
    asset: AVAsset, layout: SphericalLayout, frames: SphericalPreviewFrames, liveView: any SphericalViewSource
) async throws -> (item: AVPlayerItem, composition: AVVideoComposition) {
    let playable = try await SphericalComposition.playableAsset(from: asset, layout: layout)
    let composition = try await SphericalComposition.videoComposition(
        for: playable, layout: layout, liveView: liveView, previewFrames: frames,
        renderSize: SphericalComposition.previewRenderSize, configuration: SphericalRenderConfiguration.sourceColor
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

/// A player to look around in a 360° video with. It stores nothing.
@MainActor
final class Viewer: SphericalViewingPlayer {
    let player = AVPlayer()
    let liveView = LiveSphericalView()
    let frames = SphericalPreviewFrames()
    private(set) var composition: AVVideoComposition?

    func show(_ asset: AVAsset, layout: SphericalLayout) async throws {
        observeSphericalPreviewMode()
        let made = try await previewItem(asset: asset, layout: layout, frames: frames, liveView: liveView)
        composition = made.composition
        player.replaceCurrentItem(with: made.item)
    }

    func steady(_ motion: SphericalMotionCorrection?) {
        liveView.motion = motion
        redrawSphericalPicture()
    }

    func close() {
        frames.setModeObserver(nil)
        player.replaceCurrentItem(with: nil)
        frames.removeAll()
    }
}

/// Lies over the picture: drag to look around, pinch or scroll to zoom, double-tap
/// to look ahead again.
struct LookLayer: View {
    let viewer: Viewer
    @State private var session = SphericalLookSession()

    var body: some View {
        Color.clear
            .contentShape(Rectangle())
            .sphericalLookGestures(enabled: true, session: session, context: viewer.sphericalLookContext)
            .onDisappear { session.cancel(in: viewer.sphericalLookContext) }
    }
}
#endif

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

    #if !os(tvOS)
    @Test(.enabled(if: canStitch, "This machine has no GPU that runs the stitch kernels."))
    @MainActor
    func aViewer() async throws {
        let video = PaintedVideo.fisheyes
        let layout = try video.layout()
        try await video.withAsset { @MainActor asset in
            let viewer = Viewer()
            try await viewer.show(asset, layout: layout)
            _ = LookLayer(viewer: viewer).body
            let session = SphericalLookSession(), context = viewer.sphericalLookContext
            session.pointerMoved(dx: 0, dy: 0, viewportWidth: 1000, in: context)
            session.pointerMoved(dx: 300, dy: 0, viewportWidth: 1000, in: context)
            session.pointerEnded(committing: true, in: context)
            let turned = viewer.sphericalView(at: 0)
            #expect(turned != .front && viewer.liveView.draft == nil)
            let shown = try await middle(of: try #require(viewer.player.currentItem))
            let off = try video.colour(at: turned, layout: layout) - shown
            #expect(max(abs(off.x), abs(off.y), abs(off.z)) < 8, "\(off)")

            viewer.steady(nil)
            viewer.resetSphericalView()
            #expect(viewer.sphericalView(at: 0) == .front)
            viewer.close()
            #expect(viewer.player.currentItem == nil && viewer.sphericalLookTime == 0)
        }
    }
    #endif

    @Test(.enabled(if: canStitch, "This machine has no GPU that runs the stitch kernels."))
    func anExport() async throws {
        let video = PaintedVideo.sphere
        let layout = try video.layout()
        let spec = SphericalRenderSpec(
            layout: layout, defaultPath: SphericalViewPath(.back), exportMode: .reframed(aspect: .square, resolution: .hd1080)
        )
        let whole = CMTimeRange(start: .zero, duration: CMTime(value: 3, timescale: 30))
        let turned = SphericalView(yawDegrees: 60, pitchDegrees: 20)
        try await video.withAsset { asset in
            for (clip, view) in [(nil, .back), (SphericalViewPath(turned), turned)] as [(SphericalViewPath?, SphericalView)] {
                let made = try await exportComposition(of: asset, as: spec, clip: clip, range: whole)
                #expect(made.composition.renderSize == CGSize(width: 1920, height: 1920))
                #expect(made.colour.colorProperties?[AVVideoColorPrimariesKey] == made.composition.colorPrimaries)
                #expect(!made.colour.isHDR && made.colour.process == nil)
                let generator = AVAssetImageGenerator(asset: made.asset)
                generator.videoComposition = made.composition
                let shown = try middle(of: try await generator.image(at: .zero).image)
                let off = try video.colour(at: view, layout: layout) - shown
                #expect(max(abs(off.x), abs(off.y), abs(off.z)) < 8, "\(view): \(off)")
            }
        }
    }

    @Test(.enabled(if: canStitch, "This machine has no GPU that runs the stitch kernels."))
    func theColourOfTheSource() async throws {
        let video = PaintedVideo.sphere
        let layout = try video.layout()
        try await video.withAsset { asset in
            let thumbnail = try await SphericalStillComposition.frontThumbnail(
                from: asset, layout: layout, maximumSize: CGSize(width: 512, height: 288),
                configuration: SphericalRenderConfiguration.sourceColor
            )
            let off = try video.colour(at: .front, layout: layout) - middle(of: thumbnail)
            #expect(max(abs(off.x), abs(off.y), abs(off.z)) < 8, "\(off)")
        }
    }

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
