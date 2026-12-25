//
//  SphericalRenderMemoryTests.swift
//  Trimly360KitTests
//
//  A stitch samples each lens anywhere, so Core Image needs every lens
//  texture whole in one render, at the working format's size (RGBAh: 8 bytes
//  a pixel). A context whose memory limit is below that fails the render with
//  "memory requirement … too big" — and `CIContext.render(_:to:CVPixelBuffer)`
//  swallows the error, leaving the output untouched (all zeros). Measured on an
//  Apple TV 4K (A12): the default limit there is 128 MB, an X5's two 3840²
//  lenses need 235 929 600 bytes. The Mac's default limit is far above that;
//  capping a Mac context reproduces it exactly (`belowTheLensesNothingIsDrawn`).
//

import TrimlyMediaKitTestSupport
@_spi(Trimly360Kit) import TrimlyMediaKit
import CoreImage
import CoreVideo
import Foundation
import Testing
@testable import Trimly360Kit

@Suite("Spherical render memory", .serialized)
struct SphericalRenderMemoryTests {
    private static let mebibyte = 1 << 20

    @Test("the lens textures of one render, at the working format's 8 bytes a pixel")
    func requirement() {
        let x5 = [CGSize(width: 3840, height: 3840), CGSize(width: 3840, height: 3840)]
        // The figure Core Image reported on the Apple TV for this file.
        #expect(SphericalRenderMemory.lensBytes(textureSizes: x5) == 235_929_600)
        #expect(SphericalRenderMemory.lensBytes(textureSizes: [CGSize(width: 7680, height: 3840)]) == 235_929_600)
        #expect(SphericalRenderMemory.lensBytes(textureSizes: []) == 0)
    }

    @Test("the memory target holds the lenses with room for an output tile, never under the floor")
    func target() {
        for sizes in [
            [CGSize(width: 3840, height: 3840), CGSize(width: 3840, height: 3840)],
            [CGSize(width: 5376, height: 5376), CGSize(width: 5376, height: 5376)],
            [CGSize(width: 7680, height: 3840)],
            [CGSize(width: 4096, height: 1344), CGSize(width: 4096, height: 1344)],
        ] {
            let target = SphericalRenderMemory.memoryTargetMegabytes(textureSizes: sizes)
            let lenses = SphericalRenderMemory.lensBytes(textureSizes: sizes)
            #expect(target * Self.mebibyte >= lenses + 64 * Self.mebibyte, "\(sizes)")
            #expect(target >= SphericalRenderMemory.floorMegabytes)
            #expect(target % 64 == 0, "bucketed, so files of one camera share a context")
        }
        // The tvOS default (128 MB) cannot hold an X5's lenses; the target can.
        let x5 = SphericalRenderMemory.memoryTargetMegabytes(textureSizes: [CGSize(width: 3840, height: 3840), CGSize(width: 3840, height: 3840)])
        #expect(x5 > 128)
        #expect(SphericalRenderMemory.memoryTargetMegabytes(textureSizes: [CGSize(width: 256, height: 256)]) == SphericalRenderMemory.floorMegabytes)
    }

    @Test("a composition's context carries the target its lenses need, shared per output space and target")
    func compositionContext() {
        func context(_ sizes: [CGSize], transfer: String? = nil) -> CIContext {
            let color = VideoColorInfo.classify(extensions: transfer.map { [kCVImageBufferTransferFunctionKey as String: $0] } ?? [:])
            return SphericalRenderConfiguration.ungraded(color, budget: .init(lensTextureSizes: sizes)).context
        }
        let x5 = [CGSize(width: 3840, height: 3840), CGSize(width: 3840, height: 3840)]
        let shared = context(x5)
        #expect(shared === context(x5))
        #expect(shared !== context(x5, transfer: kCVImageBufferTransferFunction_ITU_R_2100_HLG as String))
        let target = SphericalRenderMemory.memoryTargetMegabytes(textureSizes: x5)
        // Core Image's own description is the only place the option reads back.
        #expect(shared.description.contains("memoryLimit: \(target) MB"), "\(shared.description)")
        #expect(shared !== context([CGSize(width: 256, height: 256)]))
    }

    // MARK: - Core Image behaviour

    private func lens(side: Int, seed: Int) throws -> CVPixelBuffer {
        var buffer: CVPixelBuffer?
        let attributes = [
            kCVPixelBufferIOSurfacePropertiesKey as String: [String: Int](),
            kCVPixelBufferMetalCompatibilityKey as String: true,
        ] as CFDictionary
        CVPixelBufferCreate(nil, side, side, kCVPixelFormatType_420YpCbCr8BiPlanarFullRange, attributes, &buffer)
        let pixels = try #require(buffer)
        let checker = try #require(CIFilter(name: "CICheckerboardGenerator", parameters: [
            "inputColor0": CIColor(red: 0.9, green: 0.3, blue: 0.1),
            "inputColor1": CIColor(red: 0.1, green: 0.4, blue: 0.9),
            "inputWidth": 37 + seed * 11,
        ])?.outputImage)
        CIContext().render(checker.cropped(to: CGRect(x: 0, y: 0, width: side, height: side)), to: pixels)
        return pixels
    }

    private func output() throws -> CVPixelBuffer {
        var buffer: CVPixelBuffer?
        let attributes = [kCVPixelBufferIOSurfacePropertiesKey as String: [String: Int]()] as CFDictionary
        CVPixelBufferCreate(nil, 480, 270, kCVPixelFormatType_32BGRA, attributes, &buffer)
        return try #require(buffer)
    }

    /// The share of pixels nothing was drawn into (all four bytes zero).
    private func untouchedShare(_ buffer: CVPixelBuffer) throws -> Double {
        CVPixelBufferLockBaseAddress(buffer, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
        let base = try #require(CVPixelBufferGetBaseAddress(buffer)).assumingMemoryBound(to: UInt8.self)
        let rowBytes = CVPixelBufferGetBytesPerRow(buffer)
        let width = CVPixelBufferGetWidth(buffer), height = CVPixelBufferGetHeight(buffer)
        var untouched = 0
        for y in 0..<height {
            for x in 0..<width {
                let at = y * rowBytes + x * 4
                if base[at] == 0, base[at + 1] == 0, base[at + 2] == 0, base[at + 3] == 0 { untouched += 1 }
            }
        }
        return Double(untouched) / Double(width * height)
    }

    /// The X5's two 3840² lenses through a context capped at `megabytes`.
    private func renderX5Lenses(memoryTarget megabytes: Int, halving: Bool = false) throws -> CVPixelBuffer {
        var calibration = try #require(Insta360Calibration.parseV6(Insta360Stub.x5OffsetV6))
        calibration.window = SensorWindow(sourceWidth: 5376, sourceHeight: 5376, width: 5312, height: 5312)
        let context = CIContext(options: [
            .workingColorSpace: SphericalContexts.workingColorSpace,
            .workingFormat: CIFormat.RGBAh,
            .outputColorSpace: CGColorSpace(name: CGColorSpace.sRGB)!,
            .cacheIntermediates: false,
            .memoryTarget: megabytes,
        ])
        let recipe = SphericalFrameRecipe(
            parameters: SphericalKernelParameters(layout: .dualFisheye(.twoTracks(lens0: 1, lens1: 2), calibration)),
            configuration: .sdr(context: context)
        )
        let target = try output()
        try recipe.render(
            [try lens(side: 3840, seed: 0), try lens(side: 3840, seed: 1)],
            through: .viewport(SphericalView()), at: 0, halvingLargeFisheyes: halving, into: target
        )
        return target
    }

    @Test("halved lens frames fit the default 128 MB budget of an Apple TV and keep the lens coordinates", .stitchesOnGPU)
    func halvedLensFrames() throws {
        let preview = try renderX5Lenses(memoryTarget: 128, halving: true)
        #expect(try untouchedShare(preview) < 0.01)
        let reference = try renderX5Lenses(memoryTarget: 384)
        CVPixelBufferLockBaseAddress(preview, .readOnly)
        CVPixelBufferLockBaseAddress(reference, .readOnly)
        defer {
            CVPixelBufferUnlockBaseAddress(preview, .readOnly)
            CVPixelBufferUnlockBaseAddress(reference, .readOnly)
        }
        let a = try #require(CVPixelBufferGetBaseAddress(preview)).assumingMemoryBound(to: UInt8.self)
        let b = try #require(CVPixelBufferGetBaseAddress(reference)).assumingMemoryBound(to: UInt8.self)
        let width = CVPixelBufferGetWidth(reference), height = CVPixelBufferGetHeight(reference)
        var difference = 0
        for y in 0..<height {
            let rowA = a.advanced(by: y * CVPixelBufferGetBytesPerRow(preview))
            let rowB = b.advanced(by: y * CVPixelBufferGetBytesPerRow(reference))
            for x in 0..<width {
                for channel in 0..<3 {
                    let i = x * 4 + channel
                    difference += abs(Int(rowA[i]) - Int(rowB[i]))
                }
            }
        }
        // Allow the bilinear filtering along checkerboard edges.
        #expect(Double(difference) / Double(width * height * 3) < 8)
    }

    @Test("capped at the tvOS default, an X5 stitch draws nothing — the Apple TV's black frames", .stitchesOnGPU)
    func belowTheLensesNothingIsDrawn() throws {
        #expect(try untouchedShare(renderX5Lenses(memoryTarget: 128)) > 0.99)
    }

    @Test("capped at the target this policy picks, the same stitch draws its picture", .stitchesOnGPU)
    func atTheTargetThePictureIsDrawn() throws {
        let target = SphericalRenderMemory.memoryTargetMegabytes(
            textureSizes: [CGSize(width: 3840, height: 3840), CGSize(width: 3840, height: 3840)]
        )
        #expect(try untouchedShare(renderX5Lenses(memoryTarget: target)) < 0.01)
    }
}
