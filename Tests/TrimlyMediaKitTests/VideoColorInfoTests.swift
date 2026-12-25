//
//  VideoColorInfoTests.swift
//  TrimlyMediaKitTests
//
//  What a format description's extensions say about a source, and the tags and
//  pixel format that keep it.
//

import AVFoundation
import CoreGraphics
import CoreMedia
import CoreVideo
import Foundation
import Testing
@testable import TrimlyMediaKit

@Suite("Source colour")
struct VideoColorInfoTests {

    // MARK: - classify()

    @Test func classify_hlg() {
        let ext: [String: Any] = [
            kCVImageBufferTransferFunctionKey as String: kCVImageBufferTransferFunction_ITU_R_2100_HLG as String,
            kCVImageBufferColorPrimariesKey as String: AVVideoColorPrimaries_ITU_R_2020 as String,
            kCVImageBufferYCbCrMatrixKey as String: AVVideoYCbCrMatrix_ITU_R_2020 as String,
        ]
        let info = VideoColorInfo.classify(extensions: ext)
        #expect(info.range == .hlg)
        #expect(info.transferFunction == kCVImageBufferTransferFunction_ITU_R_2100_HLG as String)
        #expect(info.primaries == AVVideoColorPrimaries_ITU_R_2020 as String)
    }

    @Test func classify_pq() {
        let ext: [String: Any] = [
            kCVImageBufferTransferFunctionKey as String: kCVImageBufferTransferFunction_SMPTE_ST_2084_PQ as String,
        ]
        let info = VideoColorInfo.classify(extensions: ext)
        #expect(info.range == .pq)
        #expect(info.primaries == nil) // not specified
    }

    @Test func classify_rec709() {
        let ext: [String: Any] = [
            kCVImageBufferTransferFunctionKey as String: "ITU_R_709_2",
            kCVImageBufferColorPrimariesKey as String: "ITU_R_709_2",
        ]
        let info = VideoColorInfo.classify(extensions: ext)
        #expect(info.range == .sdr)
    }

    @Test func classify_emptyExtensions() {
        let info = VideoColorInfo.classify(extensions: [:])
        #expect(info.range == .sdr)
        #expect(info.transferFunction == nil)
        #expect(info.primaries == nil)
        #expect(info.yCbCrMatrix == nil)
    }

    @Test func classify_appleLogOnly_isSdr() {
        // Apple Log uses kCVImageBufferLogTransferFunctionKey, not the standard
        // transfer function key. So it should be classified as SDR by our logic.
        let ext: [String: Any] = [
            kCVImageBufferYCbCrMatrixKey as String: AVVideoYCbCrMatrix_ITU_R_2020 as String,
            // No kCVImageBufferTransferFunctionKey set
        ]
        let info = VideoColorInfo.classify(extensions: ext)
        #expect(info.range == .sdr)
    }

    // MARK: - Gamut fallback when the transfer tag is missing

    @Test func classify_bt2020PrimariesNoTransfer_fallsBackToHlg() {
        // No standard transfer tag, not Apple Log, but BT.2020 primaries — an
        // untagged HDR capture. Should be treated as HLG so it reads 10-bit and
        // writes BT.2020 rather than being mislabeled 709 / decoded as 8-bit.
        let ext: [String: Any] = [
            kCVImageBufferColorPrimariesKey as String: kCVImageBufferColorPrimaries_ITU_R_2020 as String,
            kCVImageBufferYCbCrMatrixKey as String: AVVideoYCbCrMatrix_ITU_R_2020 as String,
        ]
        let info = VideoColorInfo.classify(extensions: ext)
        #expect(info.range == .hlg)
        #expect(info.isHDR)
        #expect(info.pixelFormat == kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange)
    }

    @Test func classify_bt2020PrimariesWithAppleLog_staysSdr() {
        // Apple Log over BT.2020 primaries must NOT trip the gamut fallback —
        // it is wide-gamut content for a LUT, not HLG/PQ HDR.
        let ext: [String: Any] = [
            kCVImageBufferLogTransferFunctionKey as String: kCVImageBufferLogTransferFunction_AppleLog as String,
            kCVImageBufferColorPrimariesKey as String: kCVImageBufferColorPrimaries_ITU_R_2020 as String,
        ]
        let info = VideoColorInfo.classify(extensions: ext)
        #expect(info.range == .sdr)
    }

    @Test func classify_rec709PrimariesNoTransfer_staysSdr() {
        // Plain untagged SDR (no transfer, 709 primaries) must remain SDR.
        let ext: [String: Any] = [
            kCVImageBufferColorPrimariesKey as String: "ITU_R_709_2",
        ]
        let info = VideoColorInfo.classify(extensions: ext)
        #expect(info.range == .sdr)
    }

    @Test func classify_bt2020PrimariesWith709Transfer_staysSdr() {
        // Wide-gamut SDR (explicit 709 transfer over BT.2020 primaries): a
        // present-but-SDR transfer tag must keep it SDR — the fallback only
        // applies when the transfer tag is absent.
        let ext: [String: Any] = [
            kCVImageBufferTransferFunctionKey as String: "ITU_R_709_2",
            kCVImageBufferColorPrimariesKey as String: kCVImageBufferColorPrimaries_ITU_R_2020 as String,
        ]
        let info = VideoColorInfo.classify(extensions: ext)
        #expect(info.range == .sdr)
    }

    // MARK: - avColorProperties

    @Test func avColorProperties_sdr() {
        let info = VideoColorInfo(range: .sdr, primaries: nil, transferFunction: nil, yCbCrMatrix: nil)
        let props = info.avColorProperties
        #expect(props != nil)
        #expect(props?[AVVideoTransferFunctionKey] == AVVideoTransferFunction_ITU_R_709_2)
    }

    @Test func avColorProperties_hlg_fallbackPrimaries() {
        let info = VideoColorInfo(range: .hlg, primaries: nil, transferFunction: nil, yCbCrMatrix: nil)
        let props = info.avColorProperties!
        #expect(props[AVVideoTransferFunctionKey] == AVVideoTransferFunction_ITU_R_2100_HLG)
        #expect(props[AVVideoColorPrimariesKey] == AVVideoColorPrimaries_ITU_R_2020 as String)
        #expect(props[AVVideoYCbCrMatrixKey] == AVVideoYCbCrMatrix_ITU_R_2020 as String)
    }

    @Test func avColorProperties_pq() {
        let info = VideoColorInfo(range: .pq, primaries: "custom_primaries", transferFunction: nil, yCbCrMatrix: "custom_matrix")
        let props = info.avColorProperties!
        #expect(props[AVVideoTransferFunctionKey] == AVVideoTransferFunction_SMPTE_ST_2084_PQ)
        #expect(props[AVVideoColorPrimariesKey] == "custom_primaries")
        #expect(props[AVVideoYCbCrMatrixKey] == "custom_matrix")
    }

    // MARK: - pixelFormat

    @Test func pixelFormat_sdr() {
        let info = VideoColorInfo(range: .sdr, primaries: nil, transferFunction: nil, yCbCrMatrix: nil)
        #expect(info.pixelFormat == kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange)
    }

    @Test func pixelFormat_hlg() {
        let info = VideoColorInfo(range: .hlg, primaries: nil, transferFunction: nil, yCbCrMatrix: nil)
        #expect(info.pixelFormat == kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange)
    }

    @Test func pixelFormat_pq() {
        let info = VideoColorInfo(range: .pq, primaries: nil, transferFunction: nil, yCbCrMatrix: nil)
        #expect(info.pixelFormat == kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange)
    }

    // MARK: - isHDR

    @Test func isHDR_checks() {
        #expect(VideoColorInfo(range: .sdr, primaries: nil, transferFunction: nil, yCbCrMatrix: nil).isHDR == false)
        #expect(VideoColorInfo(range: .hlg, primaries: nil, transferFunction: nil, yCbCrMatrix: nil).isHDR == true)
        #expect(VideoColorInfo(range: .pq, primaries: nil, transferFunction: nil, yCbCrMatrix: nil).isHDR == true)
    }

    // MARK: - SDR keeps the source's encoding
    //
    // `.sdr` does not mean "8-bit, tagged Rec. 709": a 10-bit SDR or Apple Log
    // clip must not lose its depth, its gamut or its log marking.

    @Test func tenBitSDR_readsAndWritesTenBit() {
        let info = VideoColorInfo.classify(extensions: [
            kCMFormatDescriptionExtension_BitsPerComponent as String: 10,
            kCVImageBufferColorPrimariesKey as String: AVVideoColorPrimaries_ITU_R_709_2,
            kCVImageBufferTransferFunctionKey as String: AVVideoTransferFunction_ITU_R_709_2,
            kCVImageBufferYCbCrMatrixKey as String: AVVideoYCbCrMatrix_ITU_R_709_2,
        ])
        #expect(info.range == .sdr)
        #expect(info.pixelFormat == kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange)
    }

    @Test func eightBitSDR_staysEightBitYCbCr() {
        let info = VideoColorInfo.classify(extensions: [
            kCMFormatDescriptionExtension_BitsPerComponent as String: 8,
            kCVImageBufferTransferFunctionKey as String: AVVideoTransferFunction_ITU_R_709_2,
        ])
        #expect(info.pixelFormat == kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange)
    }

    @Test func appleLog_isTenBit_andKeepsItsOwnTags() {
        let info = VideoColorInfo.classify(extensions: [
            kCVImageBufferLogTransferFunctionKey as String: kCVImageBufferLogTransferFunction_AppleLog as String,
            kCVImageBufferColorPrimariesKey as String: kCVImageBufferColorPrimaries_ITU_R_2020 as String,
            kCVImageBufferYCbCrMatrixKey as String: kCVImageBufferYCbCrMatrix_ITU_R_2020 as String,
        ])
        #expect(info.range == .sdr)
        #expect(info.pixelFormat == kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange)
        // Apple Log has no `AVVideoTransferFunction` value to write before
        // OS 27, so any explicit triple would colour-convert the log frames
        // into it. Leaving the key unset is what carries the source tags over.
        #expect(info.avColorProperties == nil)
    }

    @Test func wideGamutSDR_keepsItsPrimaries() {
        let info = VideoColorInfo.classify(extensions: [
            kCVImageBufferColorPrimariesKey as String: AVVideoColorPrimaries_P3_D65,
            kCVImageBufferTransferFunctionKey as String: AVVideoTransferFunction_ITU_R_709_2,
            kCVImageBufferYCbCrMatrixKey as String: AVVideoYCbCrMatrix_ITU_R_709_2,
        ])
        let props = info.avColorProperties
        #expect(props?[AVVideoColorPrimariesKey] == AVVideoColorPrimaries_P3_D65)
        #expect(props?[AVVideoTransferFunctionKey] == AVVideoTransferFunction_ITU_R_709_2)
        #expect(props?[AVVideoYCbCrMatrixKey] == AVVideoYCbCrMatrix_ITU_R_709_2)
    }

    @Test func sdSource_keepsItsMatrix() {
        let info = VideoColorInfo.classify(extensions: [
            kCVImageBufferColorPrimariesKey as String: AVVideoColorPrimaries_SMPTE_C,
            kCVImageBufferTransferFunctionKey as String: AVVideoTransferFunction_ITU_R_709_2,
            kCVImageBufferYCbCrMatrixKey as String: AVVideoYCbCrMatrix_ITU_R_601_4,
        ])
        #expect(info.avColorProperties?[AVVideoColorPrimariesKey] == AVVideoColorPrimaries_SMPTE_C)
        #expect(info.avColorProperties?[AVVideoYCbCrMatrixKey] == AVVideoYCbCrMatrix_ITU_R_601_4)
    }

    /// A tag the writer cannot take (all three keys are required, and an
    /// unknown value throws inside `AVAssetWriterInput`) falls back to Rec. 709
    /// for that component only — never a crash, never the whole triple.
    @Test func unwritableTag_fallsBackPerComponent() {
        let info = VideoColorInfo.classify(extensions: [
            kCVImageBufferColorPrimariesKey as String: AVVideoColorPrimaries_P3_D65,
            kCVImageBufferTransferFunctionKey as String: "UseGamma",
        ])
        let props = info.avColorProperties
        #expect(props?[AVVideoColorPrimariesKey] == AVVideoColorPrimaries_P3_D65)
        #expect(props?[AVVideoTransferFunctionKey] == AVVideoTransferFunction_ITU_R_709_2)
        #expect(props?[AVVideoYCbCrMatrixKey] == AVVideoYCbCrMatrix_ITU_R_709_2)
    }

    /// An untagged buffer is tagged, not converted, so Rec. 709 is a label here
    /// and not a colour change.
    @Test func untaggedSDR_isLabelledRec709() {
        let props = VideoColorInfo.classify(extensions: [:]).avColorProperties
        #expect(props?[AVVideoColorPrimariesKey] == AVVideoColorPrimaries_ITU_R_709_2)
        #expect(props?[AVVideoTransferFunctionKey] == AVVideoTransferFunction_ITU_R_709_2)
        #expect(props?[AVVideoYCbCrMatrixKey] == AVVideoYCbCrMatrix_ITU_R_709_2)
    }

    // MARK: - Decoded pictures

    @Test func aColorSpaceGivesItsRangeAndNoTags() {
        let info = VideoColorInfo(colorSpace: CGColorSpace(name: CGColorSpace.displayP3_PQ))
        #expect(info == VideoColorInfo(range: .pq, primaries: nil, transferFunction: nil, yCbCrMatrix: nil))
        #expect(VideoColorInfo(colorSpace: nil) == .unknownSDR)
    }

    @Test func rangeOfColorSpaces() {
        func range(_ name: CFString) -> MediaDynamicRange { .classify(colorSpace: CGColorSpace(name: name)) }
        #expect(range(CGColorSpace.sRGB) == .sdr)
        #expect(range(CGColorSpace.displayP3) == .sdr)
        #expect(range(CGColorSpace.itur_2100_HLG) == .hlg)
        #expect(range(CGColorSpace.itur_2100_PQ) == .pq)
        #expect(range(CGColorSpace.displayP3_HLG) == .hlg)
        #expect(range(CGColorSpace.displayP3_PQ) == .pq)
        #expect(MediaDynamicRange.classify(colorSpace: nil) == .sdr)
    }
}

@Suite("Dolby Vision profile")
struct DolbyVisionProfileTests {
    /// DOVIDecoderConfigurationRecord: [major, minor, (profile<<1 | level>>5), …].
    /// Profile 5, level 6 → byte 2 = 5<<1 = 0x0A → profile 5.
    @Test func parsesProfile5FromRealisticAtom() {
        let atom = Data([0x01, 0x00, 0x0A, 0x00, 0x00])
        #expect(VideoColorInfo.dolbyVisionProfile(fromConfigurationAtom: atom) == 5)
    }

    @Test func parsesProfile8() {
        // Profile 8 → byte 2 top-7-bits = 8 → 8<<1 = 0x10.
        let atom = Data([0x01, 0x00, 0x10])
        #expect(VideoColorInfo.dolbyVisionProfile(fromConfigurationAtom: atom) == 8)
    }

    @Test func returnsNilForTruncatedAtom() {
        #expect(VideoColorInfo.dolbyVisionProfile(fromConfigurationAtom: Data([0x01, 0x00])) == nil)
        #expect(VideoColorInfo.dolbyVisionProfile(fromConfigurationAtom: Data()) == nil)
    }

    /// A Data slice (as handed back from a dictionary) isn't necessarily
    /// zero-based; the parse must honor `startIndex`.
    @Test func honorsNonZeroSliceStartIndex() {
        let backing = Data([0xFF, 0xFF, 0x01, 0x00, 0x0A])
        let slice = backing.suffix(from: 2) // [0x01, 0x00, 0x0A]
        #expect(VideoColorInfo.dolbyVisionProfile(fromConfigurationAtom: slice) == 5)
    }

    @Test func classifyFindsTheAtom() {
        let info = VideoColorInfo.classify(extensions: [
            kCMFormatDescriptionExtension_SampleDescriptionExtensionAtoms as String: ["dvvC": Data([1, 0, 0x10, 0])],
        ])
        #expect(info.dolbyVisionProfile == 8)
    }
}
