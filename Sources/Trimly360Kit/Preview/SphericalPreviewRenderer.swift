//
//  SphericalPreviewRenderer.swift
//  Trimly360Kit
//
//  Draws a 360° frame for the screen: the lens frames the compositor kept
//  (`SphericalPreviewFrames.Frame`), stitched through a view by the frame's
//  own recipe into a buffer the display layer takes. Off the main thread, one
//  frame at a time — the surface (`SphericalPreviewPresenter`) decides what to
//  draw and when, this only draws it.
//

import AVFoundation
import CoreMedia
import CoreVideo
import Foundation

/// Rendering is complete before this buffer leaves the drawing queue. Its
/// pixels and attachments are read-only from then on.
///
/// Safety: `CVPixelBuffer` is not Sendable, but the drawing queue finishes the
/// render before handing it over, and the receiver only reads it afterwards.
nonisolated struct SphericalPreviewPicture: @unchecked Sendable {
    let pixelBuffer: CVPixelBuffer
}

@MainActor
protocol SphericalPreviewRendering {
    func present(
        _ frame: SphericalPreviewFrames.Frame,
        view: SphericalView,
        motion: SphericalMotionCorrection?,
        width: Int,
        height: Int,
        on renderer: AVSampleBufferVideoRenderer,
        completion: @escaping @Sendable (SphericalPreviewPicture?) -> Void
    )

    func flush(_ renderer: AVSampleBufferVideoRenderer)
}

// Safety: `pool`, `poolKey`, `failures`, `reuse`, `preparedLenses`, `lensPools`
// and the draw bookkeeping are touched only on the private serial `queue` (every
// entry point either dispatches onto it or `sync`s); the rest are immutable.
nonisolated final class SphericalPreviewRenderer: SphericalPreviewRendering, @unchecked Sendable {
    /// The size a surface `pixelWidth` pixels wide draws at: the preview's
    /// aspect, no larger than the size the player composes at (a wider
    /// surface scales that up), no smaller than 640, and in
    /// steps so resizing a window does not rebuild the buffers per pixel.
    static func renderSize(forPixelWidth pixelWidth: Double) -> (width: Int, height: Int) {
        let full = SphericalComposition.previewRenderSize
        let fullWidth = Double(full.width), fullHeight = Double(full.height)
        guard pixelWidth.isFinite, pixelWidth > 0, fullWidth > 0 else {
            return (Int(fullWidth), Int(fullHeight))
        }
        let width = min(fullWidth, max(minimumWidth, (pixelWidth / widthStep).rounded(.up) * widthStep))
        let height = (width * fullHeight / fullWidth / 2).rounded() * 2
        return (Int(width), Int(height))
    }

    private static let minimumWidth = 640.0
    private static let widthStep = 128.0

    /// `frame` through `view`, stabilized or levelled by `motion`, drawn into `buffer`.
    static func draw(
        _ frame: SphericalPreviewFrames.Frame, view: SphericalView, motion: SphericalMotionCorrection? = nil,
        into buffer: CVPixelBuffer
    ) throws {
        try frame.recipe.render(
            frame.lenses, through: frame.recipe.viewport(view), at: frame.seconds, motion: motion, into: buffer
        )
    }

    /// What a buffer this renderer draws into is: 8-bit BGRA, or half-float
    /// for a deep or HDR output — the formats the compositor renders into.
    static func bufferAttributes(width: Int, height: Int, deep: Bool) -> [String: Any] {
        [
            kCVPixelBufferPixelFormatTypeKey as String: deep ? kCVPixelFormatType_64RGBAHalf : kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey as String: width,
            kCVPixelBufferHeightKey as String: height,
            kCVPixelBufferMetalCompatibilityKey as String: true,
            kCVPixelBufferIOSurfacePropertiesKey as String: [String: Int](),
        ]
    }

    private struct PoolKey: Equatable {
        let width: Int
        let height: Int
        let deep: Bool
    }

    private struct LensPoolKey: Hashable {
        let width: Int
        let height: Int
    }

    private let queue = DispatchQueue(label: "Trimly360Kit.preview", qos: .userInteractive)
    /// How long after its last draw the renderer lets the lens copy go.
    private let idleRelease: TimeInterval
    /// Touched on `queue` only.
    private var pool: CVPixelBufferPool?
    private var poolKey: PoolKey?
    private var failures = 0
    /// The paused frame's lens frames, converted once (`SphericalLensReuse`).
    private var reuse = SphericalLensReuse()
    private var preparedLenses: SphericalLensTextures?
    private var lensPools: [LensPoolKey: CVPixelBufferPool] = [:]
    private var drawGeneration = 0
    private var preparationFailures = 0

    init(idleRelease: TimeInterval = 1) {
        self.idleRelease = idleRelease
    }

    /// Draws `frame` through `view` at `width` × `height` and hands it to
    /// `renderer` to show at once. `completion` receives the submitted picture
    /// on the drawing queue.
    func present(
        _ frame: SphericalPreviewFrames.Frame,
        view: SphericalView,
        motion: SphericalMotionCorrection? = nil,
        width: Int,
        height: Int,
        on renderer: AVSampleBufferVideoRenderer,
        completion: @escaping @Sendable (SphericalPreviewPicture?) -> Void
    ) {
        // Safety: `AVSampleBufferVideoRenderer` is not Sendable; it is handed to the
        // drawing queue, which is the only place that uses it until `completion`.
        nonisolated(unsafe) let renderer = renderer
        queue.async { [self] in
            completion(draw(frame, view: view, motion: motion, width: width, height: height, on: renderer))
        }
    }

    /// Drops what `renderer` shows — the item changed, or the surface left.
    func flush(_ renderer: AVSampleBufferVideoRenderer) {
        // Safety: as in `present` — the drawing queue is the renderer's only user.
        nonisolated(unsafe) let renderer = renderer
        queue.async { [self] in
            releaseLenses()
            renderer.flush(removingDisplayedImage: true, completionHandler: nil)
        }
    }

    /// Tests: `frame` drawn on the drawing queue, as `present` draws it.
    func drawForTesting(
        _ frame: SphericalPreviewFrames.Frame, view: SphericalView, motion: SphericalMotionCorrection? = nil,
        into buffer: CVPixelBuffer
    ) throws {
        // Safety: `queue.sync` runs the closure to completion before returning, so
        // the buffer is never used by two threads at once.
        nonisolated(unsafe) let buffer = buffer
        try queue.sync { try render(frame, view: view, motion: motion, into: buffer) }
    }

    /// Tests: whether a converted copy of some frame's lenses is kept.
    var holdsPreparedLenses: Bool { queue.sync { preparedLenses != nil } }

    /// On `queue`. `draw`, stitching a frame drawn before from the copy of
    /// its lens frames converted on its second draw.
    private func render(
        _ frame: SphericalPreviewFrames.Frame, view: SphericalView, motion: SphericalMotionCorrection?,
        into buffer: CVPixelBuffer
    ) throws {
        defer { scheduleRelease() }
        let recipe = frame.recipe
        let key = SphericalLensReuse.Key(seconds: frame.seconds, lenses: frame.lenses, context: recipe.context)
        switch reuse.decide(key) {
        case .direct:
            preparedLenses = nil
        case .prepare:
            do {
                preparedLenses = try recipe.prepare(frame.lenses, buffer: lensBuffer)
            } catch {
                preparedLenses = nil
                notePreparation(String(describing: error))
            }
            reuse.prepared(preparedLenses != nil)
        case .reuse:
            break
        }
        guard let preparedLenses else {
            try Self.draw(frame, view: view, motion: motion, into: buffer)
            return
        }
        try recipe.render(preparedLenses, through: recipe.viewport(view), at: frame.seconds, motion: motion, into: buffer)
    }

    /// On `queue`: drops the lens copy once no draw came for `idleRelease`.
    private func scheduleRelease() {
        guard preparedLenses != nil || !lensPools.isEmpty else { return }
        drawGeneration &+= 1
        let generation = drawGeneration
        queue.asyncAfter(deadline: .now() + idleRelease) { [weak self] in
            guard let self, drawGeneration == generation else { return }
            releaseLenses()
        }
    }

    /// On `queue`.
    private func releaseLenses() {
        preparedLenses = nil
        lensPools.removeAll()
        reuse.reset()
    }

    /// On `queue`: a half-float buffer the size of a lens, for its copy.
    private func lensBuffer(width: Int, height: Int) -> CVPixelBuffer? {
        let key = LensPoolKey(width: width, height: height)
        if lensPools[key] == nil {
            var made: CVPixelBufferPool?
            let attributes = Self.bufferAttributes(width: width, height: height, deep: true)
            CVPixelBufferPoolCreate(nil, nil, attributes as CFDictionary, &made)
            lensPools[key] = made
        }
        guard let pool = lensPools[key] else { return nil }
        var buffer: CVPixelBuffer?
        CVPixelBufferPoolCreatePixelBuffer(nil, pool, &buffer)
        return buffer
    }

    /// On `queue`.
    private func draw(
        _ frame: SphericalPreviewFrames.Frame,
        view: SphericalView,
        motion: SphericalMotionCorrection?,
        width: Int,
        height: Int,
        on renderer: AVSampleBufferVideoRenderer
    ) -> SphericalPreviewPicture? {
        guard let buffer = buffer(width: width, height: height, deep: frame.recipe.rendersDeep) else {
            note("no buffer")
            return nil
        }
        do {
            try render(frame, view: view, motion: motion, into: buffer)
        } catch {
            note(String(describing: error))
            return nil
        }
        guard let sample = Self.sampleBuffer(buffer) else {
            note("no sample buffer")
            return nil
        }
        // A renderer that failed (the app was in the background) takes
        // nothing more until it is flushed.
        if renderer.status == .failed || renderer.requiresFlushToResumeDecoding {
            renderer.flush()
        }
        renderer.enqueue(sample)
        return SphericalPreviewPicture(pixelBuffer: buffer)
    }

    private func buffer(width: Int, height: Int, deep: Bool) -> CVPixelBuffer? {
        let key = PoolKey(width: width, height: height, deep: deep)
        if poolKey != key || pool == nil {
            var made: CVPixelBufferPool?
            let attributes = Self.bufferAttributes(width: width, height: height, deep: deep)
            CVPixelBufferPoolCreate(nil, nil, attributes as CFDictionary, &made)
            pool = made
            poolKey = key
        }
        guard let pool else { return nil }
        var buffer: CVPixelBuffer?
        CVPixelBufferPoolCreatePixelBuffer(nil, pool, &buffer)
        return buffer
    }

    /// `buffer` as a sample the display layer shows as soon as it gets it.
    static func sampleBuffer(_ buffer: CVPixelBuffer) -> CMSampleBuffer? {
        var format: CMVideoFormatDescription?
        guard CMVideoFormatDescriptionCreateForImageBuffer(
            allocator: nil, imageBuffer: buffer, formatDescriptionOut: &format
        ) == noErr, let format else { return nil }
        var timing = CMSampleTimingInfo(
            duration: .invalid,
            presentationTimeStamp: CMClockGetTime(CMClockGetHostTimeClock()),
            decodeTimeStamp: .invalid
        )
        var sample: CMSampleBuffer?
        guard CMSampleBufferCreateReadyWithImageBuffer(
            allocator: nil, imageBuffer: buffer, formatDescription: format,
            sampleTiming: &timing, sampleBufferOut: &sample
        ) == noErr, let sample else { return nil }
        if let attachments = CMSampleBufferGetSampleAttachmentsArray(sample, createIfNecessary: true),
           CFArrayGetCount(attachments) > 0 {
            let first = unsafeBitCast(CFArrayGetValueAtIndex(attachments, 0), to: CFMutableDictionary.self)
            CFDictionarySetValue(
                first,
                Unmanaged.passUnretained(kCMSampleAttachmentKey_DisplayImmediately).toOpaque(),
                Unmanaged.passUnretained(kCFBooleanTrue).toOpaque()
            )
        }
        return sample
    }

    /// A conversion that failed: the frame is drawn from its lens frames.
    /// Logged like `note`.
    private func notePreparation(_ what: String) {
        preparationFailures += 1
        if preparationFailures == 1 || preparationFailures % 120 == 0 {
            SphericalLog.write(.info, category: .media, "preview.lenses.prepare.failed \(what) count=\(self.preparationFailures)")
        }
    }

    /// Logged for the first failure and then every 120th, so a broken frame
    /// does not write a line per refresh.
    private func note(_ what: String) {
        failures += 1
        if failures == 1 || failures % 120 == 0 {
            SphericalLog.write(.error, category: .media, "preview.draw.failed \(what) count=\(self.failures)")
        }
    }
}
