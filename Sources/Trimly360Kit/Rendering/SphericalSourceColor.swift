//
//  SphericalSourceColor.swift
//  Trimly360Kit
//
//  What the format description of a lens track says about its colour, as far
//  as a stitch that keeps this colour needs it.
//

import AVFoundation
import CoreMedia
import CoreVideo
import Foundation

nonisolated struct SphericalSourceColor: Equatable, Sendable {
    enum Range: Sendable { case sdr, hlg, pq }

    let range: Range
    /// The tags that keep this colour. Nil for a log encoding: no value of
    /// `AVVideoTransferFunctionKey` stands for one, and any other value would
    /// convert the frames.
    let colorProperties: [String: String]?
    /// Whether 8 bits would lose precision the source has.
    let isDeep: Bool

    init(extensions: [String: Any], codecType: FourCharCode? = nil) {
        func tag(_ key: CFString) -> String? { extensions[key as String] as? String }
        let primaries = tag(kCVImageBufferColorPrimariesKey)
        let transfer = tag(kCVImageBufferTransferFunctionKey)
        let matrix = tag(kCVImageBufferYCbCrMatrixKey)
        let isLog = tag(kCVImageBufferLogTransferFunctionKey) != nil

        range = switch transfer {
        case AVVideoTransferFunction_ITU_R_2100_HLG: .hlg
        case AVVideoTransferFunction_SMPTE_ST_2084_PQ: .pq
        // BT.2020 without any transfer function is almost always HDR that
        // was not tagged, and cameras record HLG.
        case nil where !isLog && primaries == AVVideoColorPrimaries_ITU_R_2020: .hlg
        default: .sdr
        }

        let bits = (extensions[kCMFormatDescriptionExtension_BitsPerComponent as String] as? NSNumber)?.intValue
        isDeep = range != .sdr || isLog || bits.map { $0 > 8 } ?? codecType.map(Self.proRes.contains) ?? false

        /// Tags AVFoundation refuses to write become Rec. 709.
        func writable(_ tag: String?, _ allowed: [String], else standard: String) -> String {
            tag.flatMap { allowed.contains($0) ? $0 : nil } ?? standard
        }
        colorProperties = switch range {
        case .sdr where isLog:
            nil
        case .sdr:
            [
                AVVideoColorPrimariesKey: writable(primaries, [
                    AVVideoColorPrimaries_SMPTE_C, AVVideoColorPrimaries_P3_D65, AVVideoColorPrimaries_ITU_R_2020,
                ], else: AVVideoColorPrimaries_ITU_R_709_2),
                AVVideoTransferFunctionKey: writable(transfer, [
                    AVVideoTransferFunction_IEC_sRGB, AVVideoTransferFunction_Linear,
                ], else: AVVideoTransferFunction_ITU_R_709_2),
                AVVideoYCbCrMatrixKey: writable(matrix, [
                    AVVideoYCbCrMatrix_ITU_R_601_4, AVVideoYCbCrMatrix_ITU_R_2020,
                ], else: AVVideoYCbCrMatrix_ITU_R_709_2),
            ]
        case .hlg, .pq:
            [
                AVVideoColorPrimariesKey: primaries ?? AVVideoColorPrimaries_ITU_R_2020,
                AVVideoTransferFunctionKey: range == .hlg
                    ? AVVideoTransferFunction_ITU_R_2100_HLG : AVVideoTransferFunction_SMPTE_ST_2084_PQ,
                AVVideoYCbCrMatrixKey: matrix ?? AVVideoYCbCrMatrix_ITU_R_2020,
            ]
        }
    }

    /// Of the first format of `track`; untagged SDR when it cannot be read.
    static func load(from track: AVAssetTrack) async -> SphericalSourceColor {
        guard let format = try? await track.load(.formatDescriptions).first else {
            return SphericalSourceColor(extensions: [:])
        }
        return SphericalSourceColor(
            extensions: CMFormatDescriptionGetExtensions(format) as? [String: Any] ?? [:],
            codecType: CMFormatDescriptionGetMediaSubType(format)
        )
    }

    /// Codecs that are never 8-bit and often do not say so.
    private static let proRes: Set<FourCharCode> = [
        kCMVideoCodecType_AppleProRes4444XQ, kCMVideoCodecType_AppleProRes4444,
        kCMVideoCodecType_AppleProRes422HQ, kCMVideoCodecType_AppleProRes422,
        kCMVideoCodecType_AppleProRes422LT, kCMVideoCodecType_AppleProRes422Proxy,
        kCMVideoCodecType_AppleProResRAWHQ, kCMVideoCodecType_AppleProResRAW,
    ]
}
