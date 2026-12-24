//
//  SphericalLensReuse.swift
//  Trimly360Kit
//
//  A paused 360° frame redrawn through a moving view. A draw from the lens frames
//  converts both whole into the working space (YCbCr → linear RGB, two 3840²
//  passes) to show 2 MP of them: measured on an M4 Pro, 8–10 ms a draw — past a
//  120 Hz refresh on its own — of which 6–9 ms submits those passes. With the
//  lens frames converted once into this renderer's copy and the stitch sampling
//  it: 2.7–2.9 ms, 1 pass, 2.1 MP, the same pixels. The draw that makes the copy
//  costs no more than a draw from the lens frames.
//
//  The renderer keeps that copy itself (`SphericalFrameRecipe.prepare`), not
//  Core Image's intermediate cache — faster still when it hits (0.7 ms), but a
//  cached `CIImage` hits only when the same instance is drawn again, each new one
//  adds an entry that stays until the shared context is cleared (measured: 14 GB
//  over 68 draws), and that context is the compositor's and an export's too. A
//  copy of its own is bounded — two lens-sized half-float buffers — and gone once
//  the renderer idles.
//
//  A frame is converted on its second draw, not its first: playing without a
//  drag draws each frame once, and should not pay for a copy it never reads.
//

import CoreImage
import CoreVideo
import Foundation

/// The images a recipe stitches one frame from: the lens frames as the
/// decoder delivered them, or the copy `SphericalFrameRecipe.prepare` made
/// of them in the working space.
///
/// Safety: `CVPixelBuffer` is not Sendable, but the value is immutable and the
/// renderer only reads it on its one drawing queue.
nonisolated struct SphericalLensTextures: @unchecked Sendable {
    /// One per kernel texture, in the kernel's order.
    let textures: [CIImage]
    /// The first lens the decoder delivered: the colour an output without tags
    /// of its own takes.
    let delivered: CVPixelBuffer
    /// The space the decoder delivered the lens frames in, which the caller's step is told.
    let sourceSpace: CGColorSpace?
    /// The delivered lens frame's width, which supersampling measures against.
    let sourceWidth: CGFloat
}

/// When the renderer draws a frame straight from its lens frames, converts
/// them, or stitches from the copy it converted. Pure: the renderer owns the
/// copy and asks this what to do with each draw.
nonisolated struct SphericalLensReuse {
    /// Which frame a draw is of. Lens buffers come from pools: a buffer that
    /// came back with another time, or that something wrote into since (its
    /// surface's seed moved), holds another frame.
    struct Key: Equatable {
        let seconds: Double
        let lenses: [ObjectIdentifier?]
        let seeds: [UInt32]
        /// The context the copy was converted with — its working space.
        let context: ObjectIdentifier

        init(seconds: Double, lenses: [CVPixelBuffer?], context: CIContext) {
            self.seconds = seconds
            self.lenses = lenses.map { $0.map(ObjectIdentifier.init) }
            seeds = lenses.map { lens in
                lens.flatMap { CVPixelBufferGetIOSurface($0)?.takeUnretainedValue() }.map(IOSurfaceGetSeed) ?? 0
            }
            self.context = ObjectIdentifier(context)
        }
    }

    enum Decision: Equatable {
        /// Stitch from the lens frames.
        case direct
        /// Convert the lens frames, keep the copy, and stitch from it.
        case prepare
        /// Stitch from the copy made for this frame.
        case reuse
    }

    private enum State {
        case drawnOnce, preparing, prepared, failed
    }

    private var key: Key?
    private var state = State.drawnOnce

    mutating func decide(_ key: Key) -> Decision {
        guard key == self.key else {
            self.key = key
            state = .drawnOnce
            return .direct
        }
        switch state {
        case .drawnOnce:
            state = .preparing
            return .prepare
        case .prepared:
            return .reuse
        case .preparing, .failed:
            return .direct
        }
    }

    /// The outcome of the `.prepare` just decided. A conversion that failed
    /// is not tried again for the same frame.
    mutating func prepared(_ succeeded: Bool) {
        guard state == .preparing else { return }
        state = succeeded ? .prepared : .failed
    }

    /// The copy is gone: the next draw of any frame starts over.
    mutating func reset() {
        key = nil
        state = .drawnOnce
    }
}
