//
//  SphericalSharedContextTests.swift
//  Trimly360KitTests
//
//  Compositions of one colour and lens size render through one process-wide
//  context. Measured on macOS 27.2 with synthetic 420f lens frames: when the three
//  kernels are compiled as one library (one `CIKernel.kernels(withMetalString:)`
//  call), the second of the two two-texture kernels a context renders draws pure
//  black — EAC then Mei, and Mei then EAC — at real (4096x1344 / 3840²) and tiny
//  texture sizes, colour-managed or not; the kernel rendered first keeps rendering
//  right, and pairs with the one-texture equirect kernel are fine. The same
//  kernels, each compiled from its own source string, render right in any order.
//  That is why `SphericalKernel` compiles one library per kernel.
//

@_spi(Trimly360Kit) import TrimlyMediaKit
import CoreImage
import CoreVideo
import Foundation
import Testing
@testable import Trimly360Kit

/// Lens frames, layouts and readback.
private enum SharedContextFixture {
    /// The context every SDR spherical composition of small lenses renders
    /// through (one memory-target bucket: `SphericalRenderMemory`).
    static func sharedContext() -> CIContext {
        SphericalContexts.context(output: CGColorSpace.sRGB, memoryTarget: SphericalRenderMemory.floorMegabytes)
    }

    /// A context of the same configuration nobody else has rendered through.
    static func freshContext() -> CIContext {
        CIContext(options: [
            .workingColorSpace: SphericalContexts.workingColorSpace,
            .workingFormat: CIFormat.RGBAh,
            .outputColorSpace: CGColorSpace(name: CGColorSpace.sRGB)!,
            .cacheIntermediates: false,
        ])
    }

    static func buffer(width: Int, height: Int, format: OSType) throws -> CVPixelBuffer {
        var buffer: CVPixelBuffer?
        let attributes = [
            kCVPixelBufferIOSurfacePropertiesKey as String: [String: Int](),
            kCVPixelBufferMetalCompatibilityKey as String: true,
        ] as CFDictionary
        CVPixelBufferCreate(nil, width, height, format, attributes, &buffer)
        return try #require(buffer)
    }

    /// A busy, non-solid lens frame as a decoder delivers it (420f).
    static func lens(width: Int, height: Int, seed: Int) throws -> CVPixelBuffer {
        let pixels = try buffer(width: width, height: height, format: kCVPixelFormatType_420YpCbCr8BiPlanarFullRange)
        let checker = try #require(CIFilter(name: "CICheckerboardGenerator", parameters: [
            "inputColor0": CIColor(red: 0.9, green: 0.3, blue: 0.1),
            "inputColor1": CIColor(red: 0.1, green: 0.4, blue: 0.9),
            "inputWidth": 7 + seed * 3,
        ])?.outputImage)
        let gradient = try #require(CIFilter(name: "CILinearGradient", parameters: [
            "inputPoint0": CIVector(x: 0, y: 0),
            "inputPoint1": CIVector(x: CGFloat(width), y: CGFloat(height)),
            "inputColor0": CIColor(red: 0, green: 0, blue: 0, alpha: 0.6),
            "inputColor1": CIColor(red: 1, green: 1, blue: 1, alpha: 0.6),
        ])?.outputImage)
        let image = gradient.composited(over: checker).cropped(to: CGRect(x: 0, y: 0, width: width, height: height))
        CIContext().render(image, to: pixels)
        return pixels
    }

    /// The share of (near) black pixels of a BGRA buffer.
    static func blackShare(_ buffer: CVPixelBuffer) throws -> Double {
        let bytes = try bgra(buffer)
        var black = 0
        for at in stride(from: 0, to: bytes.count, by: 4) where bytes[at] < 3 && bytes[at + 1] < 3 && bytes[at + 2] < 3 {
            black += 1
        }
        return Double(black) / Double(bytes.count / 4)
    }

    /// Mean absolute difference per colour channel, in levels of 255.
    static func meanDifference(_ a: CVPixelBuffer, _ b: CVPixelBuffer) throws -> Double {
        let x = try bgra(a), y = try bgra(b)
        var sum = 0.0
        for at in stride(from: 0, to: min(x.count, y.count), by: 4) {
            for c in 0..<3 { sum += abs(Double(x[at + c]) - Double(y[at + c])) }
        }
        return sum / Double(min(x.count, y.count) / 4 * 3)
    }

    private static func bgra(_ buffer: CVPixelBuffer) throws -> [UInt8] {
        CVPixelBufferLockBaseAddress(buffer, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
        let base = try #require(CVPixelBufferGetBaseAddress(buffer)).assumingMemoryBound(to: UInt8.self)
        let rowBytes = CVPixelBufferGetBytesPerRow(buffer)
        let width = CVPixelBufferGetWidth(buffer), height = CVPixelBufferGetHeight(buffer)
        var bytes = [UInt8](repeating: 0, count: width * height * 4)
        for y in 0..<height {
            for x in 0..<width * 4 { bytes[y * width * 4 + x] = base[y * rowBytes + x] }
        }
        return bytes
    }

    /// An X5's Mei lenses through its sensor window.
    static func x5() throws -> LensCalibration {
        var calibration = try #require(Insta360Calibration.parseV6(Insta360Stub.x5OffsetV6))
        calibration.window = SensorWindow(sourceWidth: 5376, sourceHeight: 5376, width: 5312, height: 5312)
        return calibration
    }

    /// One layout per kernel, with its lens frames (small: size does not matter).
    static func cases() throws -> [(name: String, layout: SphericalLayout, lenses: [CVPixelBuffer])] {
        let geometry = GoProEACGeometry(trackWidth: 4096, trackHeight: 1344)
        return [
            ("Mei", .dualFisheye(.twoTracks(lens0: 1, lens1: 2), try x5()),
             [try lens(width: 384, height: 384, seed: 0), try lens(width: 384, height: 384, seed: 1)]),
            ("EAC", .goProEAC(geometry, faceTracks: FaceTrackPair(first: 1, second: 6)),
             [try lens(width: 512, height: 168, seed: 2), try lens(width: 512, height: 168, seed: 3)]),
            ("equirect", .equirectangular(.full), [try lens(width: 512, height: 256, seed: 4)]),
        ]
    }

    static let width = 480
    static let height = 270
}

@Suite("Spherical kernels sharing one context", .serialized)
struct SphericalSharedContextTests {
    /// One front view of `layout`, through the recipe every compositor runs.
    private func render(_ layout: SphericalLayout, _ lenses: [CVPixelBuffer], context: CIContext) throws -> CVPixelBuffer {
        let output = try SharedContextFixture.buffer(
            width: SharedContextFixture.width, height: SharedContextFixture.height, format: kCVPixelFormatType_32BGRA
        )
        let recipe = SphericalFrameRecipe(
            parameters: SphericalKernelParameters(layout: layout),
            viewportTangentScale: 1,
            configuration: .sdr(context: context)
        )
        try recipe.render(lenses, through: .viewport(SphericalView()), at: 0, into: output)
        return output
    }

    @Test("each kernel renders right after any other in one context — the shared one included", .stitchesOnGPU)
    func everyOrderInOneContext() throws {
        let cases = try SharedContextFixture.cases()
        var expected: [String: CVPixelBuffer] = [:]
        for item in cases {
            let alone = try render(item.layout, item.lenses, context: SharedContextFixture.freshContext())
            let black = try SharedContextFixture.blackShare(alone)
            #expect(black < 0.01, "\(item.name) alone: \(black) black")
            expected[item.name] = alone
        }
        for first in cases {
            for second in cases where second.name != first.name {
                let context = SharedContextFixture.freshContext()
                _ = try render(first.layout, first.lenses, context: context)
                let after = try render(second.layout, second.lenses, context: context)
                let black = try SharedContextFixture.blackShare(after)
                let difference = try SharedContextFixture.meanDifference(after, try #require(expected[second.name]))
                #expect(black < 0.01, "\(second.name) after \(first.name): \(black) black")
                #expect(difference < 0.5, "\(second.name) after \(first.name): mean difference \(difference)")
            }
        }
        // And the process-wide context, through all three in turn twice.
        let shared = SharedContextFixture.sharedContext()
        for item in cases + cases {
            let rendered = try render(item.layout, item.lenses, context: shared)
            let difference = try SharedContextFixture.meanDifference(rendered, try #require(expected[item.name]))
            #expect(difference < 0.5, "\(item.name) in the shared context: mean difference \(difference)")
        }
    }

    @Test("a composition renders through the process-wide context of its colour and lens size")
    func compositionsShareTheCachedContext() throws {
        let budget = SphericalRenderBudget(lensTextureSizes: [CGSize(width: 384, height: 384), CGSize(width: 384, height: 384)])
        let configuration = SphericalRenderConfiguration.ungraded(VideoColorInfo.classify(extensions: [:]), budget: budget)
        #expect(configuration.context === SharedContextFixture.sharedContext())
    }
}
