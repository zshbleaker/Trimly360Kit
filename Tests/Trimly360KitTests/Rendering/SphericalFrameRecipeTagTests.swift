//
//  SphericalFrameRecipeTagTests.swift
//  Trimly360KitTests
//
//  The colour tags a stitched frame's buffer leaves with: output buffers come
//  from pools and are reused, so a frame must not keep an earlier frame's tags,
//  and an output without tags of its own takes only the colour of its lens frame
//  — not the YUV siting or clean aperture of a buffer it is not.
//

import AVFoundation
import CoreVideo
import Foundation
import Testing
@testable import Trimly360Kit

@Suite("Spherical frame recipe colour tags")
struct SphericalFrameRecipeTagTests {
    private static func buffer(_ format: OSType, width: Int = 64, height: Int = 32) throws -> CVPixelBuffer {
        var made: CVPixelBuffer?
        let attributes: [String: Any] = [kCVPixelBufferIOSurfacePropertiesKey as String: [String: Int]()]
        try #require(CVPixelBufferCreate(nil, width, height, format, attributes as CFDictionary, &made) == kCVReturnSuccess)
        return try #require(made)
    }

    private static func attachment(_ buffer: CVPixelBuffer, _ key: CFString) -> CFTypeRef? {
        CVBufferCopyAttachment(buffer, key, nil)
    }

    private static func string(_ buffer: CVPixelBuffer, _ key: CFString) -> String? {
        attachment(buffer, key) as? String
    }

    /// A pool buffer an HDR10 frame was rendered into before.
    private static func recycledHDRBuffer(_ format: OSType = kCVPixelFormatType_64RGBAHalf) throws -> CVPixelBuffer {
        let output = try buffer(format)
        CVBufferSetAttachment(output, kCVImageBufferColorPrimariesKey, kCVImageBufferColorPrimaries_ITU_R_2020, .shouldPropagate)
        CVBufferSetAttachment(output, kCVImageBufferTransferFunctionKey, kCVImageBufferTransferFunction_SMPTE_ST_2084_PQ, .shouldPropagate)
        CVBufferSetAttachment(output, kCVImageBufferYCbCrMatrixKey, kCVImageBufferYCbCrMatrix_ITU_R_2020, .shouldPropagate)
        CVBufferSetAttachment(output, kCVImageBufferMasteringDisplayColorVolumeKey, Data(repeating: 1, count: 24) as CFData, .shouldPropagate)
        CVBufferSetAttachment(output, kCVImageBufferContentLightLevelInfoKey, Data(repeating: 2, count: 4) as CFData, .shouldPropagate)
        return output
    }

    /// An Apple Log lens frame as a decoder delivers it: 4:2:0 YUV, its colour,
    /// its chroma siting and a clean aperture of its own.
    private static func appleLogLens() throws -> CVPixelBuffer {
        let lens = try buffer(kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange)
        CVBufferSetAttachment(lens, kCVImageBufferColorPrimariesKey, kCVImageBufferColorPrimaries_ITU_R_2020, .shouldPropagate)
        CVBufferSetAttachment(lens, kCVImageBufferTransferFunctionKey, kCVImageBufferTransferFunction_ITU_R_709_2, .shouldPropagate)
        CVBufferSetAttachment(lens, kCVImageBufferYCbCrMatrixKey, kCVImageBufferYCbCrMatrix_ITU_R_2020, .shouldPropagate)
        CVBufferSetAttachment(lens, kCVImageBufferLogTransferFunctionKey, kCVImageBufferLogTransferFunction_AppleLog, .shouldPropagate)
        CVBufferSetAttachment(lens, kCVImageBufferChromaLocationTopFieldKey, kCVImageBufferChromaLocation_Left, .shouldPropagate)
        CVBufferSetAttachment(lens, kCVImageBufferChromaLocationBottomFieldKey, kCVImageBufferChromaLocation_Left, .shouldPropagate)
        let aperture: [String: Any] = [
            kCVImageBufferCleanApertureWidthKey as String: 60, kCVImageBufferCleanApertureHeightKey as String: 30,
            kCVImageBufferCleanApertureHorizontalOffsetKey as String: 0, kCVImageBufferCleanApertureVerticalOffsetKey as String: 0,
        ]
        CVBufferSetAttachment(lens, kCVImageBufferCleanApertureKey, aperture as CFDictionary, .shouldPropagate)
        return lens
    }

    @Test("an ungraded log frame in a recycled HDR10 buffer carries the lens's colour and no HDR metadata")
    func ungradedOutputDropsAnEarlierFramesHDRTags() throws {
        let output = try Self.recycledHDRBuffer()
        SphericalFrameRecipe.tag(output, as: nil, source: try Self.appleLogLens())

        #expect(Self.string(output, kCVImageBufferTransferFunctionKey) == kCVImageBufferTransferFunction_ITU_R_709_2 as String)
        #expect(Self.string(output, kCVImageBufferLogTransferFunctionKey) == kCVImageBufferLogTransferFunction_AppleLog as String)
        #expect(Self.string(output, kCVImageBufferColorPrimariesKey) == kCVImageBufferColorPrimaries_ITU_R_2020 as String)
        #expect(Self.attachment(output, kCVImageBufferMasteringDisplayColorVolumeKey) == nil)
        #expect(Self.attachment(output, kCVImageBufferContentLightLevelInfoKey) == nil)
    }

    @Test("an ungraded RGB output takes the lens frame's colour, not its chroma siting or clean aperture")
    func ungradedOutputTakesColourOnly() throws {
        let output = try Self.buffer(kCVPixelFormatType_32BGRA)
        SphericalFrameRecipe.tag(output, as: nil, source: try Self.appleLogLens())

        #expect(Self.attachment(output, kCVImageBufferChromaLocationTopFieldKey) == nil)
        #expect(Self.attachment(output, kCVImageBufferChromaLocationBottomFieldKey) == nil)
        #expect(Self.attachment(output, kCVImageBufferCleanApertureKey) == nil)
        // The matrix stays: a compositor's RGB output names the one its encoder converts with.
        #expect(Self.string(output, kCVImageBufferYCbCrMatrixKey) == kCVImageBufferYCbCrMatrix_ITU_R_2020 as String)
    }

    @Test("a graded SDR frame in a recycled HDR10 buffer is tagged Rec. 709 with no HDR metadata")
    func gradedOutputDropsAnEarlierFramesHDRTags() throws {
        let output = try Self.recycledHDRBuffer(kCVPixelFormatType_32BGRA)
        SphericalFrameRecipe.tag(output, as: SphericalRenderConfiguration.sdr().colorProperties, source: try Self.appleLogLens())

        #expect(Self.string(output, kCVImageBufferTransferFunctionKey) == kCVImageBufferTransferFunction_ITU_R_709_2 as String)
        #expect(Self.string(output, kCVImageBufferColorPrimariesKey) == kCVImageBufferColorPrimaries_ITU_R_709_2 as String)
        #expect(Self.attachment(output, kCVImageBufferMasteringDisplayColorVolumeKey) == nil)
        #expect(Self.attachment(output, kCVImageBufferContentLightLevelInfoKey) == nil)
        #expect(Self.attachment(output, kCVImageBufferLogTransferFunctionKey) == nil)
    }

    @Test("no lens frame at all leaves an ungraded output untagged rather than with an earlier frame's tags")
    func noLensClearsStaleTags() throws {
        let output = try Self.recycledHDRBuffer()
        SphericalFrameRecipe.tag(output, as: nil, source: nil)
        #expect(Self.attachment(output, kCVImageBufferTransferFunctionKey) == nil)
        #expect(Self.attachment(output, kCVImageBufferMasteringDisplayColorVolumeKey) == nil)
    }
}
