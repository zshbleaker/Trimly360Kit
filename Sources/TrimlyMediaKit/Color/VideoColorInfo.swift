//
//  VideoColorInfo.swift
//  TrimlyMediaKit
//
//  What a source's encoding is, read from its format description or from the
//  colour space of a decoded picture.
//

import AVFoundation
@preconcurrency import CoreFoundation
import CoreGraphics
import CoreMedia
import CoreVideo
import Foundation

/// How a source encodes its colour: its dynamic range, its own tags and its
/// bit depth.
///
/// `range` is only one derived fact. The bit depth, the log marking and the
/// source's own tags travel with it because every re-encode depends on them:
/// 10-bit P3 and Apple Log are both `.sdr`, and neither should come out as
/// 8-bit Rec. 709.
///
/// The `Codable` form uses the property names as keys and leaves out what is
/// `nil`; it is stable, so it can be stored.
public nonisolated struct VideoColorInfo: Equatable, Sendable, Codable {
    /// The dynamic range. Camera log is `.sdr`.
    public let range: MediaDynamicRange
    /// The colour primaries tag, as a `kCVImageBufferColorPrimaries_…` value.
    public let primaries: String?
    /// The transfer function tag, as a `kCVImageBufferTransferFunction_…` value.
    public let transferFunction: String?
    /// The YCbCr matrix tag, as a `kCVImageBufferYCbCrMatrix_…` value.
    public let yCbCrMatrix: String?
    /// Deepest component bit depth, when the format says (the extension is
    /// often absent) or the codec implies it. `nil` reads as 8.
    public let bitsPerComponent: Int?
    /// The value of `kCVImageBufferLogTransferFunctionKey`: Apple Log or Apple
    /// Log 2. Such footage has no standard transfer tag. Other cameras' log
    /// formats do not say what they are here.
    public let logTransferFunction: String?
    /// The Dolby Vision profile. A decoded HLG picture alone cannot tell Dolby
    /// Vision from plain HLG.
    public let dolbyVisionProfile: Int?

    /// Describes a source whose encoding is known some other way.
    public init(
        range: MediaDynamicRange,
        primaries: String?,
        transferFunction: String?,
        yCbCrMatrix: String?,
        bitsPerComponent: Int? = nil,
        logTransferFunction: String? = nil,
        dolbyVisionProfile: Int? = nil
    ) {
        self.range = range
        self.primaries = primaries
        self.transferFunction = transferFunction
        self.yCbCrMatrix = yCbCrMatrix
        self.bitsPerComponent = bitsPerComponent
        self.logTransferFunction = logTransferFunction
        self.dolbyVisionProfile = dolbyVisionProfile
    }

    /// The range a still's tagged colour space implies, with no tags. For a
    /// picture that comes without a video track: a photo, a screenshot, an
    /// image another framework decoded.
    public init(colorSpace: CGColorSpace?) {
        self.init(
            range: MediaDynamicRange.classify(colorSpace: colorSpace),
            primaries: nil,
            transferFunction: nil,
            yCbCrMatrix: nil
        )
    }

    /// Untagged 8-bit SDR: the answer for "no video track" and "unreadable format".
    public static let unknownSDR = VideoColorInfo(
        range: .sdr, primaries: nil, transferFunction: nil, yCbCrMatrix: nil
    )

    /// Whether this is an HDR source.
    public var isHDR: Bool { range != .sdr }
}

// MARK: - Reading a source

extension VideoColorInfo {
    /// Classifies a format description's extensions.
    ///
    /// BT.2020 primaries without any transfer function are taken for HLG: such
    /// a source is almost always an HDR capture that lost its tag. It is a
    /// guess, and camera log grading does not rely on it.
    ///
    /// - Parameters:
    ///   - extensions: `CMFormatDescriptionGetExtensions` of a video format.
    ///   - codecType: the format's media subtype, for codecs whose bit depth is
    ///     part of the codec itself (ProRes is never 8-bit), as the
    ///     `BitsPerComponent` extension is often absent.
    public static func classify(
        extensions: [String: Any],
        codecType: FourCharCode? = nil
    ) -> VideoColorInfo {
        let transferFunction = extensions[kCVImageBufferTransferFunctionKey as String] as? String
        let primaries = extensions[kCVImageBufferColorPrimariesKey as String] as? String
        let matrix = extensions[kCVImageBufferYCbCrMatrixKey as String] as? String
        // Apple Log carries its own transfer-function key (not the standard
        // one) and is handled via LUT as a wide-gamut SDR-style source, so its
        // presence must suppress the gamut fallback below.
        let logTransferFunction = extensions[kCVImageBufferLogTransferFunctionKey as String] as? String
        let declaredBits = (extensions[kCMFormatDescriptionExtension_BitsPerComponent as String] as? NSNumber)?
            .intValue

        let hdrTransferFunctions: Set<String> = [
            kCVImageBufferTransferFunction_ITU_R_2100_HLG as String,
            kCVImageBufferTransferFunction_SMPTE_ST_2084_PQ as String,
        ]
        let wideGamutPrimaries = kCVImageBufferColorPrimaries_ITU_R_2020 as String

        let range: MediaDynamicRange
        if let tf = transferFunction, hdrTransferFunctions.contains(tf) {
            range = tf == (kCVImageBufferTransferFunction_ITU_R_2100_HLG as String) ? .hlg : .pq
        } else if transferFunction == nil,
                  logTransferFunction == nil,
                  primaries == wideGamutPrimaries {
            // No standard transfer tag and not Apple Log, yet the source carries
            // BT.2020 primaries: almost always an untagged HDR capture. Treat
            // it as HLG (the dominant camera HDR transfer) so it's read at
            // 10-bit and written with BT.2020 color, instead of being silently
            // mislabeled Rec. 709 and decoded as 8-bit.
            range = .hlg
        } else {
            range = .sdr
        }

        return VideoColorInfo(
            range: range,
            primaries: primaries,
            transferFunction: transferFunction,
            yCbCrMatrix: matrix,
            bitsPerComponent: declaredBits ?? codecType.flatMap(Self.impliedBitsPerComponent),
            logTransferFunction: logTransferFunction,
            dolbyVisionProfile: dolbyVisionProfile(in: extensions)
        )
    }

    private static func dolbyVisionProfile(in extensions: [String: Any]) -> Int? {
        guard let atoms = extensions[kCMFormatDescriptionExtension_SampleDescriptionExtensionAtoms as String]
            as? [String: Any] else { return nil }
        for key in ["dvcC", "dvvC", "dvwC"] {
            if let data = atoms[key] as? Data,
               let profile = dolbyVisionProfile(fromConfigurationAtom: data) {
                return profile
            }
        }
        return nil
    }

    /// Parse `dv_profile` from a DOVIDecoderConfigurationRecord (`dvcC`/`dvvC`
    /// atom payload): byte 0 = version major, byte 1 = version minor, and the
    /// top 7 bits of byte 2 are `dv_profile`. Returns nil when the payload is
    /// too short.
    static func dolbyVisionProfile(fromConfigurationAtom data: Data) -> Int? {
        guard data.count >= 3 else { return nil }
        return Int(data[data.startIndex + 2]) >> 1
    }

    /// Bit depth a codec guarantees on its own. ProRes 422 is 10-bit and
    /// 4444 is 12-bit by definition; everything else has to say so.
    private static func impliedBitsPerComponent(_ codecType: FourCharCode) -> Int? {
        switch codecType {
        case kCMVideoCodecType_AppleProRes4444, kCMVideoCodecType_AppleProRes4444XQ:
            return 12
        case kCMVideoCodecType_AppleProRes422, kCMVideoCodecType_AppleProRes422HQ,
             kCMVideoCodecType_AppleProRes422LT, kCMVideoCodecType_AppleProRes422Proxy,
             kCMVideoCodecType_AppleProResRAW, kCMVideoCodecType_AppleProResRAWHQ:
            return 10
        default:
            return nil
        }
    }

    /// Reads the first format description of a video track. ``unknownSDR`` when
    /// it cannot be loaded.
    public static func load(from track: AVAssetTrack) async -> VideoColorInfo {
        guard let formatDescriptions = try? await track.load(.formatDescriptions),
              let desc = formatDescriptions.first else {
            return .unknownSDR
        }
        let extensions = CMFormatDescriptionGetExtensions(desc) as? [String: Any] ?? [:]
        return classify(
            extensions: extensions,
            codecType: CMFormatDescriptionGetMediaSubType(desc)
        )
    }

    /// Reads the first video track of an asset. ``unknownSDR`` when there is
    /// none or it cannot be loaded.
    public static func load(from asset: AVAsset) async -> VideoColorInfo {
        guard let track = try? await asset.loadTracks(withMediaType: .video).first else {
            return .unknownSDR
        }
        return await load(from: track)
    }
}

// MARK: - What the decoder delivered

extension VideoColorInfo {
    /// This source as a decoded frame of it actually carries it: what a
    /// still's colour plan is built from.
    ///
    /// The track says what was *recorded*; the pixels say what the decoder
    /// *delivered*. An `AVAssetImageGenerator` that forces SDR has already
    /// tone-mapped an HLG or PQ frame, and planning those pixels from the track
    /// would tone-map them a second time, to about 0.57 of their brightness.
    public func asDecoded(in frame: CGImage) -> VideoColorInfo {
        asDelivered(in: frame.colorSpace)
    }

    /// ``asDecoded(in:)`` for pixels known only by their colour space (a
    /// composition handler's `sourceImage`).
    ///
    /// Only ever *narrows* to SDR. A frame still carrying HDR (BT.2100 tagged
    /// or extended range) keeps the recorded range even when the framework
    /// re-encoded it into another HDR transfer: the table's input domain is
    /// defined by the recording, and Core Image converts whatever transfer the
    /// frame arrives in back to linear on its own.
    public func asDelivered(in colorSpace: CGColorSpace?) -> VideoColorInfo {
        let delivered = MediaDynamicRange.classify(colorSpace: colorSpace)
        let stillHDR = delivered != .sdr
            || colorSpace.map { CGColorSpaceUsesExtendedRange($0) } == true
        if stillHDR {
            return isHDR ? self : VideoColorInfo(
                range: delivered == .sdr ? range : delivered,
                primaries: primaries, transferFunction: nil, yCbCrMatrix: yCbCrMatrix,
                bitsPerComponent: bitsPerComponent, logTransferFunction: logTransferFunction
            )
        }
        guard isHDR else { return self }
        // The decoder re-encoded the frame; the recorded tags describe pixels
        // this bitmap no longer holds.
        return VideoColorInfo(
            range: .sdr, primaries: nil, transferFunction: nil, yCbCrMatrix: nil,
            bitsPerComponent: bitsPerComponent, logTransferFunction: logTransferFunction
        )
    }

    /// Whether the source is Apple Log / Apple Log 2.
    public var isLog: Bool { logTransferFunction != nil }

    /// An HDR range nothing tagged: `classify`'s BT.2020-without-transfer
    /// guess. A camera log table does not trust it.
    public var rangeIsInferred: Bool { isHDR && transferFunction == nil }

    /// Whether the source declares its HDR range with an HLG or PQ transfer
    /// function, which is what a decoder asked for SDR tone-maps. False for a
    /// log recording and for a range guessed from BT.2020 primaries.
    public var hasTaggedHDRTransfer: Bool { isHDR && !isLog && !rangeIsInferred }
}

// MARK: - Writing it again

extension VideoColorInfo {
    /// Whether reading or re-encoding this source at 8 bits would lose
    /// precision it has: HDR, log, or a deeper-than-8-bit SDR encoding.
    public var isHighBitDepth: Bool {
        isHDR || isLog || (bitsPerComponent ?? 8) > 8
    }

    /// The colour properties that *preserve* this source, for
    /// `AVVideoColorPropertiesKey` or a video composition. `nil` means "set
    /// nothing", so that the frames' own tags carry over.
    ///
    /// - HDR falls back to BT.2020 primaries and matrix when the source does
    ///   not specify them.
    /// - SDR passes the source's own three tags through. Setting Rec. 709 for
    ///   every source would be a colour *conversion* (see `AVVideoSettings.h`),
    ///   so P3 or SMPTE-C would be re-coloured. A tag that is missing or that
    ///   `AVAssetWriter` does not take falls back to its Rec. 709 value, which
    ///   for an untagged source is a label and not a conversion.
    /// - Apple Log returns `nil`: before OS 27 no `AVVideoSettings` value writes
    ///   it, and any explicit tags would convert the log frames into them.
    public var avColorProperties: [String: String]? {
        if range == .sdr, isLog { return nil }
        return Self.colorProperties(
            for: range, primaries: primaries, transferFunction: transferFunction, yCbCrMatrix: yCbCrMatrix
        )
    }

    /// The one table of writer tags, keyed by encoding. A source's own triple
    /// is passed through (``avColorProperties``); a graded output passes none
    /// and gets its table's declared encoding (the grade output).
    public static func colorProperties(
        for range: MediaDynamicRange,
        primaries: String? = nil,
        transferFunction: String? = nil,
        yCbCrMatrix: String? = nil
    ) -> [String: String] {
        func hdr(_ transfer: String) -> [String: String] {
            [
                AVVideoColorPrimariesKey: primaries ?? (AVVideoColorPrimaries_ITU_R_2020 as String),
                AVVideoTransferFunctionKey: transfer,
                AVVideoYCbCrMatrixKey: yCbCrMatrix ?? (AVVideoYCbCrMatrix_ITU_R_2020 as String),
            ]
        }
        switch range {
        case .sdr:
            return [
                AVVideoColorPrimariesKey: writable(primaries, in: writablePrimaries)
                    ?? AVVideoColorPrimaries_ITU_R_709_2,
                AVVideoTransferFunctionKey: writable(transferFunction, in: writableTransferFunctions)
                    ?? AVVideoTransferFunction_ITU_R_709_2,
                AVVideoYCbCrMatrixKey: writable(yCbCrMatrix, in: writableMatrices)
                    ?? AVVideoYCbCrMatrix_ITU_R_709_2,
            ]
        case .hlg: return hdr(AVVideoTransferFunction_ITU_R_2100_HLG)
        case .pq: return hdr(AVVideoTransferFunction_SMPTE_ST_2084_PQ)
        }
    }

    // The CoreVideo tag strings and the AVVideoSettings values are the same
    // strings; these are the ones AVAssetWriterInput accepts on every
    // supported platform. Anything else would throw inside the writer.
    private static let writablePrimaries: Set<String> = [
        AVVideoColorPrimaries_ITU_R_709_2, AVVideoColorPrimaries_SMPTE_C,
        AVVideoColorPrimaries_P3_D65, AVVideoColorPrimaries_ITU_R_2020,
    ]
    private static let writableTransferFunctions: Set<String> = [
        AVVideoTransferFunction_ITU_R_709_2, AVVideoTransferFunction_IEC_sRGB,
        AVVideoTransferFunction_Linear,
    ]
    private static let writableMatrices: Set<String> = [
        AVVideoYCbCrMatrix_ITU_R_709_2, AVVideoYCbCrMatrix_ITU_R_601_4,
        AVVideoYCbCrMatrix_ITU_R_2020,
    ]

    private static func writable(_ tag: String?, in allowed: Set<String>) -> String? {
        guard let tag, allowed.contains(tag) else { return nil }
        return tag
    }

    /// A pixel format for reading and writing this source without losing
    /// precision: 4:2:0 video range, 10-bit for anything deeper than 8 bits.
    ///
    /// Not BGRA for 8 bits: decoding to 32-bit RGB and back takes about 2.7
    /// times the bytes, and the step from video range to full-range RGB clips
    /// the super-whites (Y 236–254) that camera footage carries.
    public var pixelFormat: OSType {
        isHighBitDepth
            ? kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange
            : kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange
    }
}
