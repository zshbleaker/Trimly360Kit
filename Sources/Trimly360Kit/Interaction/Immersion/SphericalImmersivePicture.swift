//
//  SphericalImmersivePicture.swift
//  Trimly360Kit
//
//  The picture an immersed viewer stands in: the player's 360° item, drawn
//  whole. The counterpart of `SphericalPreviewPresenter` for a surface with no
//  view of its own — the viewer's head chooses what they see — so each video
//  frame is stitched once, through the whole-sphere projection a 360° export
//  uses, and not again until the next one. Stabilization, horizon levelling
//  and the caller's processing come with the frame's recipe, as they do in
//  the window.
//
//  Frames go to an `AVSampleBufferVideoRenderer`, which a RealityKit
//  `VideoMaterial` shows: the system reads the buffer's colour tags, HDR
//  included, as it does for the window's layer.
//
//  It is the player's drawing surface while attached, under the same rules
//  (`SphericalPreviewFrames`): whoever hosts it calls `refresh(at:)` at every
//  rendered frame of the space, and a frame the compositor had to stitch
//  itself comes as a smaller whole sphere, marked as one.
//

#if !os(tvOS)
import AVFoundation
import Foundation

/// Draws a player's 360° video as a whole sphere, for a picture that surrounds the
/// viewer.
///
/// Give ``renderer`` to a RealityKit `VideoMaterial` on a ``SphericalImmersiveMesh``,
/// attach the picture to the player, and call ``refresh(at:)`` for every frame of the
/// space. The player's item is made as for a ``SphericalPreviewPresenter``. While it is
/// attached it draws in the presenter's place.
///
/// Not available on tvOS.
@MainActor
public final class SphericalImmersivePicture {
    /// Where the frames go.
    public let renderer = AVSampleBufferVideoRenderer()

    private let drawing: SphericalSphereDrawing
    private var source: SphericalPreviewSource?
    private weak var player: AVPlayer?
    private weak var item: AVPlayerItem?
    private var output: SphericalPreviewOutput?

    private var current: (sequence: Int, frame: SphericalPreviewFrames.Frame)? {
        didSet {
            let presents = current != nil
            if presents != (oldValue != nil) { source?.frames.notePresenting(presents, by: self) }
        }
    }
    private var displayed: DrawKey?
    private var isDrawing = false
    private var drawFailures = 0
    private var canvas = SphericalImmersiveCanvas(sourcePixelsPerRadian: 0)
    private var canvasIsForItem = false
    /// Bumped when the picture moves to another item or stops drawing.
    private var epoch = 0
    /// Pictures shown since it attached.
    private(set) var shownFrames = 0

    private struct DrawKey: Equatable {
        let sequence: Int
        let motion: SphericalMotionCorrection?
        let size: SphericalImmersiveCanvas.Size
    }

    /// A picture that is not attached.
    public init() {
        drawing = SphericalSphereDrawing()
    }

    // MARK: - Attachment

    /// Whether it draws a player's picture.
    public var isAttached: Bool { source != nil }

    /// Whether it draws `player`. When the caller replaces its player, attach the
    /// picture to the new one.
    public func isAttached(to player: AVPlayer) -> Bool {
        isAttached && self.player === player
    }

    /// Takes over drawing `player`'s 360° items.
    public func attach(player: AVPlayer, source: SphericalPreviewSource) {
        detach()
        self.player = player
        self.source = source
        shownFrames = 0
        adopt(player.currentItem)
        source.frames.attachDisplay(owner: self, drawsWholeSphere: true) { [weak self] in
            DispatchQueue.main.async { [weak self] in
                MainActor.assumeIsolated { _ = self?.draw() }
            }
        }
        SphericalLog.write(.info, category: .media, "immersive.attach output=\(self.output != nil)")
    }

    /// Hands the player's picture back to the surface that had it.
    public func detach() {
        guard let source else { return }
        source.frames.detachDisplay(owner: self)
        SphericalLog.write(.info, category: .media, "immersive.detach shown=\(self.shownFrames) width=\(self.canvas.size.width)")
        adopt(nil)
        self.source = nil
        player = nil
    }

    private func adopt(_ item: AVPlayerItem?) {
        epoch += 1
        current = nil
        displayed = nil
        drawFailures = 0
        canvasIsForItem = false
        if let item, item !== self.item { source?.frames.noteItemChanged() }
        self.item = item
        output = item?.outputs.lazy.compactMap { $0 as? SphericalPreviewOutput }.first
        drawing.flush(renderer)
    }

    // MARK: - The loop

    /// Draws the video frame the player shows at `hostTime`, if it is a new one.
    ///
    /// - Parameter hostTime: When the next frame of the space is shown, in seconds of
    ///   the host clock (`CACurrentMediaTime()`).
    public func refresh(at hostTime: CFTimeInterval) {
        guard let source, let player else { return }
        if player.currentItem !== item { adopt(player.currentItem) }
        guard source.frames.isDisplay(self) else { return }
        source.frames.noteRefresh(by: self)
        if let output {
            let time = output.itemTime(forHostTime: hostTime)
            var shown = CMTime.invalid
            if output.hasNewPixelBuffer(forItemTime: time),
               let buffer = output.copyPixelBuffer(forItemTime: time, itemTimeForDisplay: &shown) {
                playerShows(buffer, at: shown.seconds, rate: Double(player.rate), frames: source.frames)
            }
        }
        draw()
    }

    private func playerShows(_ buffer: CVPixelBuffer, at seconds: Double, rate: Double, frames: SphericalPreviewFrames) {
        if let taken = frames.take(at: seconds, rate: rate) {
            current = taken
        } else if !frames.isPlaceholder(buffer) {
            frames.noteComposedFrame(at: seconds)
            current = nil
            displayed = nil
            // A viewport composed before this surface took over is not a
            // sphere: the last picture stays until a whole one arrives.
            guard SphericalPreviewFrames.isWholeSphere(buffer) else { return }
            epoch += 1
            shownFrames += 1
            drawing.show(SphericalPreviewPicture(pixelBuffer: buffer), on: renderer)
        } else {
            frames.noteMissingLensFrames(rate: rate)
        }
    }

    @discardableResult
    private func draw() -> Bool {
        guard let source, let current, player?.currentItem === item,
              source.frames.isDisplay(self), source.frames.defersToDisplay else { return false }
        if !canvasIsForItem {
            canvas = SphericalImmersiveCanvas(sourcePixelsPerRadian: current.frame.sourcePixelsPerRadian)
            canvasIsForItem = true
        }
        let motion = source.liveView.motion
        let key = DrawKey(sequence: current.sequence, motion: motion, size: canvas.size)
        guard key != displayed else { return false }
        // One at a time; the newest frame is drawn when this one is done.
        guard !isDrawing else { return true }
        isDrawing = true
        let epoch = epoch
        drawing.draw(current.frame, motion: motion, size: key.size, on: renderer) { [weak self] seconds in
            DispatchQueue.main.async { [weak self] in
                MainActor.assumeIsolated { self?.finished(key, in: seconds, epoch: epoch) }
            }
        }
        return true
    }

    /// `seconds` the draw took; nil when it failed.
    private func finished(_ key: DrawKey, in seconds: Double?, epoch: Int) {
        isDrawing = false
        guard let source else { return }
        defer { draw() }
        guard epoch == self.epoch, source.frames.isDisplay(self) else { return }
        guard let seconds else {
            drawFailures += 1
            if drawFailures >= 2 {
                current = nil
                source.frames.noteRenderingFailed(by: self)
            }
            return
        }
        displayed = key
        drawFailures = 0
        shownFrames += 1
        let rate = Double(player?.rate ?? 0)
        let interval = rate > 0 ? current?.frame.frameInterval.map { $0 / rate } : nil
        if canvas.noteDraw(seconds: seconds, frameInterval: interval) {
            SphericalLog.write(.info, category: .media, "immersive.canvas width=\(self.canvas.size.width) after draws of \(String(format: "%.1f", seconds * 1000))ms")
        }
    }
}

nonisolated extension SphericalPreviewFrames.Frame {
    var sourcePixelsPerRadian: Double {
        guard let lens = lenses.lazy.compactMap({ $0 }).first else { return 0 }
        return recipe.parameters.sourcePixelsPerRadian(textureWidth: Double(CVPixelBufferGetWidth(lens)))
    }
}

/// Stitches whole spheres off the main thread, one at a time.
///
/// Safety: `pool`, `poolKey` and `failures` are touched only on the private
/// serial `queue`; the queue itself is immutable.
nonisolated final class SphericalSphereDrawing: @unchecked Sendable {
    private struct PoolKey: Equatable {
        let size: SphericalImmersiveCanvas.Size
        let deep: Bool
    }

    // Each 5760-wide draw autoreleases Core Image objects holding frames.
    private let queue = DispatchQueue(
        label: "Trimly360Kit.immersive", qos: .userInteractive, autoreleaseFrequency: .workItem
    )
    private var pool: CVPixelBufferPool?
    private var poolKey: PoolKey?
    private var failures = 0

    func draw(
        _ frame: SphericalPreviewFrames.Frame,
        motion: SphericalMotionCorrection?,
        size: SphericalImmersiveCanvas.Size,
        on renderer: AVSampleBufferVideoRenderer,
        completion: @escaping @Sendable (Double?) -> Void
    ) {
        // Safety: not Sendable; only the drawing queue enqueues to it.
        nonisolated(unsafe) let renderer = renderer
        queue.async { [self] in
            let start = ProcessInfo.processInfo.systemUptime
            do {
                let buffer = try stitched(frame, motion: motion, size: size)
                enqueue(buffer, on: renderer)
                completion(ProcessInfo.processInfo.systemUptime - start)
            } catch {
                failures += 1
                if failures == 1 || failures % 120 == 0 {
                    SphericalLog.write(.error, category: .media, "immersive.draw.failed \(String(describing: error)) count=\(failures)")
                }
                completion(nil)
            }
        }
    }

    func show(_ picture: SphericalPreviewPicture, on renderer: AVSampleBufferVideoRenderer) {
        // Safety: as in `draw`.
        nonisolated(unsafe) let renderer = renderer
        queue.async { [self] in enqueue(picture.pixelBuffer, on: renderer) }
    }

    func flush(_ renderer: AVSampleBufferVideoRenderer) {
        // Safety: as in `draw`.
        nonisolated(unsafe) let renderer = renderer
        queue.async { [self] in
            pool = nil
            poolKey = nil
            renderer.flush(removingDisplayedImage: true, completionHandler: nil)
        }
    }

    /// Tests: `frame` as an immersed viewer gets it.
    func stitchedForTesting(
        _ frame: SphericalPreviewFrames.Frame, size: SphericalImmersiveCanvas.Size
    ) throws -> SphericalPreviewPicture {
        try queue.sync { SphericalPreviewPicture(pixelBuffer: try stitched(frame, motion: nil, size: size)) }
    }

    /// On `queue`.
    private func stitched(
        _ frame: SphericalPreviewFrames.Frame, motion: SphericalMotionCorrection?, size: SphericalImmersiveCanvas.Size
    ) throws -> CVPixelBuffer {
        let key = PoolKey(size: size, deep: frame.recipe.rendersDeep)
        if poolKey != key {
            var made: CVPixelBufferPool?
            let attributes = SphericalPreviewRenderer.bufferAttributes(width: size.width, height: size.height, deep: key.deep)
            CVPixelBufferPoolCreate(nil, nil, attributes as CFDictionary, &made)
            pool = made
            poolKey = key
        }
        var buffer: CVPixelBuffer?
        if let pool { CVPixelBufferPoolCreatePixelBuffer(nil, pool, &buffer) }
        guard let buffer else { throw SphericalCompositorError.noOutputBuffer }
        try frame.recipe.render(frame.lenses, through: .equirectangular, at: frame.seconds, motion: motion, into: buffer)
        return buffer
    }

    /// On `queue`.
    private func enqueue(_ buffer: CVPixelBuffer, on renderer: AVSampleBufferVideoRenderer) {
        guard let sample = SphericalPreviewRenderer.sampleBuffer(buffer) else { return }
        if renderer.status == .failed || renderer.requiresFlushToResumeDecoding { renderer.flush() }
        renderer.enqueue(sample)
    }
}
#endif
