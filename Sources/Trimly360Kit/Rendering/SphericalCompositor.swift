//
//  SphericalCompositor.swift
//  Trimly360Kit
//
//  The custom `AVVideoCompositing` of a spherical file.
//  `AVVideoComposition(applyingFiltersTo:)` hands its handler one source
//  image, and a raw 360° recording needs two lens tracks at once, so these
//  files get their own compositor: it takes the frames of the instruction's
//  tracks and has the instruction's `SphericalFrameTarget` draw them, through
//  the view its `SphericalViewSource` has at that time, into the output buffer:
//  stitched with `SphericalKernel`, changed by the caller's own step if there
//  is one (`SphericalRenderConfiguration`), and tagged as the composition
//  declares.
//
//  Three classes, because AVFoundation instantiates the compositor itself and
//  asks it — before any instruction — what it accepts and renders into:
//  8-bit BGRA for an SDR output, half-float for a deep or HDR one, and HDR
//  source frames only when the output is HDR (an SDR output lets AVFoundation
//  tone-map the sources first, as its own Core Image compositor does).
//
//  The player's composition can also carry a `SphericalLensFrameReceiver`, a
//  preview that draws the frames itself. A request whose lens frames it takes
//  is not stitched here at all, but answered with a placeholder — the preview
//  stitches them when that time is shown, through the view of that moment,
//  which is what lets a drag follow the finger. Decided per request; what it
//  does not take, and every export and still, is stitched here, through the
//  view read at the request.
//
//  A lens frame missing at a composition time takes that track's last frame
//  for a moment (`SourceFrameFallback`). Preview can draw a missing lens
//  black to keep the player running. Video export fails a sustained gap
//  within the selected source range.
//

import AVFoundation
import CoreImage
import CoreVideo
import Foundation

// MARK: - Instruction

/// Why a frame could not be composed. It arrives as the error of the player item,
/// asset reader or export session that asked for the frame.
///
/// `description` is plain English for logs. It is no `LocalizedError`: a caller
/// that shows it writes its own sentence.
public nonisolated enum SphericalCompositorError: Error, CustomStringConvertible, Equatable {
    /// The composition was changed by someone else.
    case wrongInstruction
    /// The system gave no buffer to render into.
    case noOutputBuffer
    /// A lens track has no frames for longer than
    /// ``SphericalComposition/maximumSourceFrameGap`` inside of the exported range.
    case missingSourceFrames(CMPersistentTrackID)

    public var description: String {
        switch self {
        case .wrongInstruction: "spherical compositor got an instruction it did not build"
        case .noOutputBuffer: "spherical compositor got no output buffer from its render context"
        case .missingSourceFrames(let trackID): "spherical source track \(trackID) has a sustained frame gap"
        }
    }
}

/// One instruction over the whole timeline (the time → view rule lives
/// in the view's source, not in a chain of instruction ranges).
///
/// Safety: an `NSObject` subclass cannot be checked. Every stored property is an
/// immutable `let` of a Sendable value, set in `init` before the instruction is
/// handed to AVFoundation.
nonisolated final class SphericalInstruction: NSObject, AVVideoCompositionInstructionProtocol, @unchecked Sendable {
    let timeRange: CMTimeRange
    let enablePostProcessing = false
    let containsTweening = true
    let requiredSourceTrackIDs: [NSValue]?
    let passthroughTrackID = kCMPersistentTrackID_Invalid

    /// One track per kernel texture, in the kernel's order (a side-by-side
    /// track twice).
    let textureTrackIDs: [CMPersistentTrackID]
    let view: any SphericalViewSource
    /// Where the frames are drawn.
    let target: any SphericalFrameTarget
    /// The stitch, the caller's step and the output's colour tags.
    let recipe: SphericalFrameRecipe
    /// Who may draw the frames in the compositor's place; nil for an export or
    /// a still, which are always stitched here.
    let receiver: (any SphericalLensFrameReceiver)?
    let exportTimeRange: CMTimeRange?

    init(
        timeRange: CMTimeRange,
        textureTrackIDs: [CMPersistentTrackID],
        view: any SphericalViewSource,
        target: any SphericalFrameTarget,
        recipe: SphericalFrameRecipe,
        receiver: (any SphericalLensFrameReceiver)? = nil,
        exportTimeRange: CMTimeRange? = nil
    ) {
        self.timeRange = timeRange
        self.textureTrackIDs = textureTrackIDs
        self.view = view
        self.target = target
        self.recipe = recipe
        self.receiver = receiver
        self.exportTimeRange = exportTimeRange
        var unique: [CMPersistentTrackID] = []
        for id in textureTrackIDs where !unique.contains(id) { unique.append(id) }
        requiredSourceTrackIDs = unique.map { NSNumber(value: $0) }
        super.init()
    }

    /// The tracks to ask for, each once.
    var uniqueTrackIDs: [CMPersistentTrackID] {
        (requiredSourceTrackIDs ?? []).compactMap { ($0 as? NSNumber)?.int32Value }
    }
}

// MARK: - Compositor

/// SDR output, 8-bit BGRA.
///
/// Safety: an `NSObject` subclass cannot be checked. `generation` is guarded by
/// `lock`; `fallback`, `missingFrames`, `placeholder` and `sized` are touched
/// only on the private serial `queue` (the compositor's own render queue); the
/// rest are immutable.
nonisolated class SphericalCompositor: NSObject, AVVideoCompositing, @unchecked Sendable {
    /// Half-float output (`SphericalRenderConfiguration.rendersHalfFloat`).
    class var rendersDeep: Bool { false }
    /// HDR source frames are taken as they are (an HDR output).
    class var acceptsHDRSources: Bool { false }

    /// The compositor class for the output `configuration` describes.
    static func compositorClass(for configuration: SphericalRenderConfiguration) -> SphericalCompositor.Type {
        if configuration.isHDR { return SphericalHDRCompositor.self }
        if configuration.rendersHalfFloat { return SphericalDeepCompositor.self }
        return SphericalCompositor.self
    }

    // Each render request must drain Core Image and Core Video's autoreleased
    // objects. On iOS, a 4K reframe of two 4K lenses otherwise retains frame
    // allocations across requests until the export exceeds its memory budget.
    private let queue = DispatchQueue(
        label: "Trimly360Kit.compositor", qos: .userInitiated, autoreleaseFrequency: .workItem
    )
    private let lock = NSLock()
    private var generation = 0
    /// Touched on `queue` only.
    private var fallback = SourceFrameFallback<CVPixelBuffer>(maximumAge: SphericalComposition.maximumSourceFrameGap.seconds)
    private var missingFrames = 0
    /// The one frame every request whose lens frames were taken is answered
    /// with, made on first use for the render context. Touched on `queue` only.
    private var placeholder: CVPixelBuffer?
    /// Buffers of another size than the render context's, while the receiver asks
    /// for them. Touched on `queue` only.
    private var sized: (size: RenderSize, pool: CVPixelBufferPool?)?

    var sourcePixelBufferAttributes: [String: any Sendable]? {
        [
            kCVPixelBufferPixelFormatTypeKey as String: [
                kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange,
                kCVPixelFormatType_420YpCbCr10BiPlanarFullRange,
                kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange,
                kCVPixelFormatType_420YpCbCr8BiPlanarFullRange,
                kCVPixelFormatType_32BGRA,
            ],
            kCVPixelBufferMetalCompatibilityKey as String: true,
            kCVPixelBufferIOSurfacePropertiesKey as String: [String: Int](),
        ]
    }

    var requiredPixelBufferAttributesForRenderContext: [String: any Sendable] {
        [
            kCVPixelBufferPixelFormatTypeKey as String: Self.rendersDeep ? kCVPixelFormatType_64RGBAHalf : kCVPixelFormatType_32BGRA,
            kCVPixelBufferMetalCompatibilityKey as String: true,
            kCVPixelBufferIOSurfacePropertiesKey as String: [String: Int](),
        ]
    }

    var supportsWideColorSourceFrames: Bool { true }
    var supportsHDRSourceFrames: Bool { Self.acceptsHDRSources }

    func renderContextChanged(_ newRenderContext: AVVideoCompositionRenderContext) {
        queue.async { [self] in
            fallback.reset()
            placeholder = nil
            sized = nil
        }
    }

    func startRequest(_ request: AVAsynchronousVideoCompositionRequest) {
        let issued = currentGeneration
        queue.async { [self] in
            guard issued == currentGeneration else {
                request.finishCancelledRequest()
                return
            }
            render(request)
        }
    }

    func cancelAllPendingVideoCompositionRequests() {
        lock.lock()
        generation += 1
        lock.unlock()
        // Every block queued before the bump finishes as cancelled; wait for them.
        queue.sync {}
    }

    private var currentGeneration: Int {
        lock.lock()
        defer { lock.unlock() }
        return generation
    }

    /// On `queue`.
    private func render(_ request: AVAsynchronousVideoCompositionRequest) {
        guard let instruction = request.videoCompositionInstruction as? SphericalInstruction else {
            request.finish(with: SphericalCompositorError.wrongInstruction)
            return
        }
        let time = request.compositionTime
        let seconds = time.seconds
        let exportStart = instruction.exportTimeRange.flatMap { range in
            range.start <= time && time < range.end ? range.start.seconds : nil
        }
        let unique = instruction.uniqueTrackIDs
        let resolved = fallback.resolve(
            time: seconds,
            delivered: unique.map { (track: $0, frame: request.sourceFrame(byTrackID: $0)) },
            requiredFrom: exportStart
        )
        if let id = resolved.missingTrack {
            let error = SphericalCompositorError.missingSourceFrames(id)
            SphericalLog.write(.error, category: .export, "\(error.description) at \(seconds)s")
            request.finish(with: error)
            return
        }
        var buffers: [CMPersistentTrackID: CVPixelBuffer] = [:]
        for (id, frame) in zip(unique, resolved.frames) { buffers[id] = frame }
        // A lens that sends nothing is drawn black; none at all for longer
        // than a frame or two is a black frame. Preview keeps playing.
        let lenses = instruction.textureTrackIDs.map { buffers[$0] }
        if lenses.contains(where: { $0 == nil }) { noteMissing(at: seconds) }

        // A preview may draw this time itself, when it is shown and through
        // the view of that moment: it gets the lens frames, the player a
        // placeholder — no stitch here. The composition's frame duration
        // counts the look-ahead it must hold.
        var picture = SphericalComposedPicture()
        if let receiver = instruction.receiver {
            let frame = SphericalLensFrames(
                seconds: seconds, lenses: lenses, recipe: instruction.recipe,
                frameInterval: request.renderContext.videoComposition.frameDuration.seconds
            )
            if receiver.put(frame) {
                if let placeholder = placeholderFrame(for: request, instruction: instruction, receiver: receiver) {
                    receiver.registerPlaceholder(placeholder)
                    request.finish(withComposedVideoFrame: placeholder)
                } else {
                    fail(request, SphericalCompositorError.noOutputBuffer, at: seconds)
                }
                return
            }
            picture = receiver.composedPicture(of: frame, after: sized?.size)
        }

        guard let output = sizedBuffer(picture.size) ?? request.renderContext.newPixelBuffer() else {
            fail(request, SphericalCompositorError.noOutputBuffer, at: seconds)
            return
        }
        do {
            try instruction.recipe.render(
                lenses, on: picture.target ?? instruction.target, through: instruction.view, at: seconds,
                halvingLargeFisheyes: picture.halvesLargeFisheyes, into: output
            )
            instruction.receiver?.noteComposed(output, as: picture, at: seconds)
            request.finish(withComposedVideoFrame: output)
        } catch {
            fail(request, error, at: seconds)
        }
    }

    /// A request answered with an error fails the player's item, so each one
    /// is logged — the player itself says only "operation stopped".
    private func fail(_ request: AVAsynchronousVideoCompositionRequest, _ error: any Error, at seconds: Double) {
        SphericalLog.write(.error, category: .media, "compositor.failed t=\(String(format: "%.3f", seconds)) \(String(describing: error))")
        request.finish(with: error)
    }

    /// A buffer of `size`, which the render context's need not have: the player
    /// hands a composed frame to its video output as it is, whatever its size
    /// (`SphericalImmersivePictureTests`). Nil without a size, or when none can
    /// be had.
    private func sizedBuffer(_ size: RenderSize?) -> CVPixelBuffer? {
        guard let size else {
            sized = nil
            return nil
        }
        if sized?.size != size {
            let attributes = SphericalFrameRecipe.bufferAttributes(width: size.width, height: size.height, deep: Self.rendersDeep)
            var pool: CVPixelBufferPool?
            CVPixelBufferPoolCreate(nil, nil, attributes as CFDictionary, &pool)
            sized = (size, pool)
        }
        guard let pool = sized?.pool else { return nil }
        var buffer: CVPixelBuffer?
        CVPixelBufferPoolCreatePixelBuffer(nil, pool, &buffer)
        return buffer
    }

    /// The black, marked frame a request is answered with whose lens frames
    /// were taken. One buffer for all of them: measured
    /// (`SphericalDeferredPreviewTests`), the player and its video output take
    /// the same buffer for frame after frame, and hand it back with its mark.
    private func placeholderFrame(
        for request: AVAsynchronousVideoCompositionRequest, instruction: SphericalInstruction,
        receiver: any SphericalLensFrameReceiver
    ) -> CVPixelBuffer? {
        if let placeholder { return placeholder }
        guard let buffer = request.renderContext.newPixelBuffer() else { return nil }
        instruction.recipe.renderBlack(into: buffer)
        type(of: receiver).markPlaceholder(buffer)
        placeholder = buffer
        return buffer
    }

    /// Logged once per second of composition time at most, so a track that
    /// ends early does not flood the log.
    private func noteMissing(at seconds: Double) {
        missingFrames += 1
        if missingFrames == 1 || missingFrames % 30 == 0 {
            SphericalLog.write(.info, category: .media, "compositor.missingSourceFrame t=\(String(format: "%.3f", seconds)) count=\(self.missingFrames)")
        }
    }
}

/// A deep SDR output (a 10-bit source graded in its own family, a tone map
/// in half-float), half-float buffers; HDR sources tone-mapped by AVFoundation.
///
/// Safety: adds no state; the conformance only restates the superclass's.
nonisolated final class SphericalDeepCompositor: SphericalCompositor, @unchecked Sendable {
    override class var rendersDeep: Bool { true }
}

/// An HDR output: half-float buffers, HDR sources as they are.
///
/// Safety: adds no state; the conformance only restates the superclass's.
nonisolated final class SphericalHDRCompositor: SphericalCompositor, @unchecked Sendable {
    override class var rendersDeep: Bool { true }
    override class var acceptsHDRSources: Bool { true }
}
