//
//  SphericalRenderConfiguration.swift
//  Trimly360Kit
//
//  What a stitch has to know about colour, and nothing about how the caller
//  decided it: the tags of the output, how deep it renders, the Core Image
//  context it renders with, and an optional step for every frame. A caller that
//  grades hands its grade in here; `sourceColor` keeps the colour of the source,
//  and is what a caller gets who says nothing.
//

import AVFoundation
import CoreImage
import Foundation
import Synchronization

/// How the frames of one composition are processed, tagged and rendered.
///
/// For every frame, in this order:
/// 1. the lens frames are stitched, in the working space of ``context``;
/// 2. a stitch rendered larger than the output (the `supersamples` of
///    ``SphericalComposition``) is scaled down to the output's size;
/// 3. ``process`` runs on that picture;
/// 4. the output buffer is tagged with ``colorProperties``, and the result is
///    rendered into it in the colour space these tags describe.
///
/// So ``process`` never sees a tag of the output, and always works at the size
/// of the output.
public nonisolated struct SphericalRenderConfiguration: Sendable {
    /// One step for every frame. It gets the stitched picture, and the colour
    /// space the decoder delivered the lens frames in: the stitch loses that
    /// space, and a composition with SDR tags gets HDR frames already
    /// tone-mapped. It runs on the render queue for every frame, so load
    /// whatever it needs before.
    public typealias FrameProcessor = @Sendable (_ picture: CIImage, _ deliveredIn: CGColorSpace?) -> CIImage

    /// Makes the configuration of one composition, once, before its first
    /// frame. The track is the one the composition takes its frame times from.
    public typealias Provider = @Sendable (
        _ timingTrack: AVAssetTrack, _ budget: SphericalRenderBudget
    ) async throws -> SphericalRenderConfiguration

    /// The tags of the output, under AVFoundation's `AVVideoColorPrimariesKey`,
    /// `AVVideoTransferFunctionKey` and `AVVideoYCbCrMatrixKey`. Nil keeps the
    /// lens frame's own tags, which is the only way to keep a log encoding.
    public let colorProperties: [String: String]?
    /// Whether the output is HDR. Only then does the decoder deliver HDR lens
    /// frames as they are. For any other output it tone-maps them first.
    public let isHDR: Bool
    /// Whether the output is rendered in half-float instead of 8 bits. An HDR
    /// output always is.
    public let rendersHalfFloat: Bool
    /// The colour space to render into when the tags of the output describe none.
    public let outputColorSpace: CGColorSpace
    /// The context every frame is rendered with. It needs a linear working
    /// space with extended range, half-float precision, and a memory target
    /// of at least ``SphericalRenderBudget/memoryTargetMegabytes``. Share one
    /// between compositions: a context is expensive to make and safe to share.
    public let context: CIContext
    /// The caller's step for every frame. Nil renders the stitch as it is.
    public let process: FrameProcessor?

    /// A configuration.
    ///
    /// - Parameters:
    ///   - colorProperties: The tags of the output; nil keeps the lens frame's.
    ///   - isHDR: Whether the output is HDR.
    ///   - rendersHalfFloat: Whether the output is deeper than 8 bits.
    ///   - outputColorSpace: The colour space for tags that describe none.
    ///   - context: The context every frame is rendered with.
    ///   - process: A step for every frame, such as a colour grade.
    public init(
        colorProperties: [String: String]?,
        isHDR: Bool,
        rendersHalfFloat: Bool,
        outputColorSpace: CGColorSpace,
        context: CIContext,
        process: FrameProcessor? = nil
    ) {
        self.colorProperties = colorProperties
        self.isHDR = isHDR
        self.rendersHalfFloat = rendersHalfFloat || isHDR
        self.outputColorSpace = outputColorSpace
        self.context = context
        self.process = process
    }
}

/// What rendering one stitch takes.
public nonisolated struct SphericalRenderBudget: Equatable, Sendable {
    /// The size in pixels of every distinct lens texture. All of them are in
    /// memory at once, whole, whatever part of the sphere is drawn.
    let lensTextureSizes: [CGSize]
    /// The `CIContextOption.memoryTarget` this needs. Core Image refuses a
    /// render above the limit of its context, and the default limit of an
    /// Apple TV (128 MB) is too small for two 3840 × 3840 lenses: every frame
    /// stays black.
    public let memoryTargetMegabytes: Int

    init(lensTextureSizes: [CGSize]) {
        self.lensTextureSizes = lensTextureSizes
        memoryTargetMegabytes = SphericalRenderMemory.memoryTargetMegabytes(textureSizes: lensTextureSizes)
    }
}

// MARK: - Default

nonisolated extension SphericalRenderConfiguration {
    /// Keeps the colour, the tags and the depth of the source, without a step of
    /// its own: what a composition or a still does that is given no configuration.
    ///
    /// Pass it to say so where colour matters, or call it from a provider of your
    /// own to build on what it gives. Its Core Image contexts are shared by the
    /// whole process.
    ///
    /// ```swift
    /// let thumbnail = try await SphericalStillComposition.frontThumbnail(
    ///     from: asset, layout: layout, maximumSize: CGSize(width: 512, height: 288),
    ///     configuration: SphericalRenderConfiguration.sourceColor
    /// )
    /// ```
    public static let sourceColor: Provider = { timingTrack, budget in
        ungraded(await .load(from: timingTrack), budget: budget)
    }

    /// The configuration that keeps `color`.
    static func ungraded(_ color: SphericalSourceColor, budget: SphericalRenderBudget) -> SphericalRenderConfiguration {
        let (output, rendered) = switch color.range {
        // A frame without usable tags is Rec. 709 as CoreMedia decodes it.
        case .sdr: (CGColorSpace.coreMedia709, CGColorSpace.sRGB)
        case .hlg: (CGColorSpace.itur_2100_HLG, CGColorSpace.itur_2100_HLG)
        case .pq: (CGColorSpace.itur_2100_PQ, CGColorSpace.itur_2100_PQ)
        }
        return SphericalRenderConfiguration(
            colorProperties: color.colorProperties,
            isHDR: color.range != .sdr,
            rendersHalfFloat: color.isDeep,
            outputColorSpace: CGColorSpace(name: output) ?? CGColorSpaceCreateDeviceRGB(),
            context: SphericalContexts.context(output: rendered, memoryTarget: budget.memoryTargetMegabytes)
        )
    }
}

/// The contexts of the default configuration, one per output space and memory
/// target for the whole process, never one per composition: each holds its
/// own Metal resources and caches. Files of one camera share a target, since
/// targets come in steps (`SphericalRenderMemory`).
nonisolated enum SphericalContexts {
    /// Extended linear sRGB: a stitch filters light, not code values, and
    /// wide gamut and HDR values outside 0…1 survive it.
    static let workingColorSpace = CGColorSpace(name: CGColorSpace.extendedLinearSRGB) ?? CGColorSpaceCreateDeviceRGB()

    private struct Key: Hashable {
        let output: String
        let memoryTarget: Int
    }

    private static let contexts = Mutex<[Key: CIContext]>([:])

    static func context(output: CFString, memoryTarget: Int) -> CIContext {
        contexts.withLock { contexts in
            let key = Key(output: output as String, memoryTarget: memoryTarget)
            if let existing = contexts[key] { return existing }
            let context = CIContext(options: [
                .workingColorSpace: workingColorSpace,
                .workingFormat: CIFormat.RGBAh,
                .outputColorSpace: CGColorSpace(name: output) ?? CGColorSpaceCreateDeviceRGB(),
                // No graph is rendered twice, so cached intermediates would only hold memory.
                .cacheIntermediates: false,
                .memoryTarget: memoryTarget,
            ])
            contexts[key] = context
            return context
        }
    }
}
