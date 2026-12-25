//
//  SphericalLensReuseTests.swift
//  Trimly360KitTests
//
//  A paused 360° frame redrawn through a moving view converts its lens
//  frames into the working space once and stitches from that copy on every
//  later draw (`SphericalLensReuse`, `SphericalFrameRecipe.prepare`). The copy
//  must draw the picture the lens frames draw, and must never outlive the frame
//  it was made from.
//

import TrimlyMediaKitTestSupport
@_spi(Trimly360Kit) import TrimlyMediaKit
import CoreImage
import CoreVideo
import Foundation
import Testing
@testable import Trimly360Kit

@Suite("Spherical lens reuse")
struct SphericalLensReuseTests {
    // MARK: - Fixtures

    private static func buffer(width: Int, height: Int, format: OSType) throws -> CVPixelBuffer {
        let attributes: [String: Any] = [
            kCVPixelBufferIOSurfacePropertiesKey as String: [String: Int](),
            kCVPixelBufferMetalCompatibilityKey as String: true,
        ]
        var made: CVPixelBuffer?
        try #require(CVPixelBufferCreate(nil, width, height, format, attributes as CFDictionary, &made) == kCVReturnSuccess)
        return try #require(made)
    }

    /// A busy lens frame tagged Rec. 709, as a decoder delivers it.
    private static func lens(side: Int = 512, format: OSType, seed: UInt8) throws -> CVPixelBuffer {
        let buffer = try buffer(width: side, height: side, format: format)
        try fill(buffer, seed: seed)
        CVBufferSetAttachment(buffer, kCVImageBufferColorPrimariesKey, kCVImageBufferColorPrimaries_ITU_R_709_2, .shouldPropagate)
        CVBufferSetAttachment(buffer, kCVImageBufferTransferFunctionKey, kCVImageBufferTransferFunction_ITU_R_709_2, .shouldPropagate)
        CVBufferSetAttachment(buffer, kCVImageBufferYCbCrMatrixKey, kCVImageBufferYCbCrMatrix_ITU_R_709_2, .shouldPropagate)
        return buffer
    }

    /// Smooth gradients that differ per plane and per `seed`.
    private static func fill(_ buffer: CVPixelBuffer, seed: UInt8) throws {
        CVPixelBufferLockBaseAddress(buffer, [])
        defer { CVPixelBufferUnlockBaseAddress(buffer, []) }
        let planes = max(1, CVPixelBufferGetPlaneCount(buffer))
        for plane in 0..<planes {
            let planar = CVPixelBufferIsPlanar(buffer)
            let base = try #require(planar ? CVPixelBufferGetBaseAddressOfPlane(buffer, plane) : CVPixelBufferGetBaseAddress(buffer))
            let rowBytes = planar ? CVPixelBufferGetBytesPerRowOfPlane(buffer, plane) : CVPixelBufferGetBytesPerRow(buffer)
            let height = planar ? CVPixelBufferGetHeightOfPlane(buffer, plane) : CVPixelBufferGetHeight(buffer)
            let bytes = base.assumingMemoryBound(to: UInt8.self)
            for y in 0..<height {
                for x in 0..<rowBytes {
                    bytes[y * rowBytes + x] = UInt8(truncatingIfNeeded: (x / 3 + y / 2) &+ Int(seed) &* 7 &+ plane &* 60)
                }
            }
        }
    }

    private static func x5() throws -> LensCalibration {
        var calibration = try #require(Insta360Calibration.parseV6(Insta360Stub.x5OffsetV6))
        calibration.window = SensorWindow(sourceWidth: 5376, sourceHeight: 5376, width: 5312, height: 5312)
        return calibration
    }

    /// The recipe a player surface draws an SDR file with.
    private static func recipe(_ layout: SphericalLayout) throws -> SphericalFrameRecipe {
        SphericalFrameRecipe(
            parameters: SphericalKernelParameters(layout: layout),
            configuration: .sdr(context: SphericalContexts.context(output: CGColorSpace.sRGB, memoryTarget: SphericalRenderMemory.floorMegabytes))
        )
    }

    private static func output() throws -> CVPixelBuffer {
        try buffer(width: 384, height: 216, format: kCVPixelFormatType_32BGRA)
    }

    private static func halfFloatBuffer(width: Int, height: Int) -> CVPixelBuffer? {
        try? buffer(width: width, height: height, format: kCVPixelFormatType_64RGBAHalf)
    }

    /// Largest and mean per-channel difference between two BGRA buffers of one size.
    private static func difference(_ a: CVPixelBuffer, _ b: CVPixelBuffer) -> (max: Int, mean: Double) {
        CVPixelBufferLockBaseAddress(a, .readOnly)
        CVPixelBufferLockBaseAddress(b, .readOnly)
        defer {
            CVPixelBufferUnlockBaseAddress(a, .readOnly)
            CVPixelBufferUnlockBaseAddress(b, .readOnly)
        }
        guard let baseA = CVPixelBufferGetBaseAddress(a), let baseB = CVPixelBufferGetBaseAddress(b) else { return (255, 255) }
        let rowA = CVPixelBufferGetBytesPerRow(a), rowB = CVPixelBufferGetBytesPerRow(b)
        let width = CVPixelBufferGetWidth(a), height = CVPixelBufferGetHeight(a)
        var largest = 0, total = 0
        for y in 0..<height {
            let pa = (baseA + y * rowA).assumingMemoryBound(to: UInt8.self)
            let pb = (baseB + y * rowB).assumingMemoryBound(to: UInt8.self)
            for x in 0..<(width * 4) where x % 4 != 3 {
                let delta = abs(Int(pa[x]) - Int(pb[x]))
                total += delta
                largest = max(largest, delta)
            }
        }
        return (largest, Double(total) / Double(width * height * 3))
    }

    private static let view = SphericalView(yawDegrees: 40, pitchDegrees: -12)

    // MARK: - When to reuse

    private func key(_ seconds: Double, _ lenses: [CVPixelBuffer?]) throws -> SphericalLensReuse.Key {
        SphericalLensReuse.Key(seconds: seconds, lenses: lenses, context: try Self.recipe(.equirectangular(.full)).context)
    }

    @Test("a frame is drawn straight from its lenses once, converted on its second draw, and reused after")
    func decisions() throws {
        let lens = try Self.lens(side: 64, format: kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange, seed: 1)
        let frame = try key(1, [lens])
        var reuse = SphericalLensReuse()
        #expect(reuse.decide(frame) == .direct, "normal playback draws a frame once: no conversion to pay for")
        #expect(reuse.decide(frame) == .prepare)
        reuse.prepared(true)
        #expect(reuse.decide(frame) == .reuse)
        #expect(reuse.decide(frame) == .reuse)

        let next = try key(2, [lens])
        #expect(reuse.decide(next) == .direct, "another frame starts over")
        #expect(reuse.decide(frame) == .direct, "and the old one's copy is gone")

        reuse.reset()
        #expect(reuse.decide(frame) == .direct)
    }

    @Test("a conversion that failed is not retried for the same frame")
    func failedPreparation() throws {
        let lens = try Self.lens(side: 64, format: kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange, seed: 1)
        let frame = try key(1, [lens])
        var reuse = SphericalLensReuse()
        _ = reuse.decide(frame)
        #expect(reuse.decide(frame) == .prepare)
        reuse.prepared(false)
        #expect(reuse.decide(frame) == .direct)
        #expect(reuse.decide(frame) == .direct)
    }

    @Test("a lens buffer the decoder rewrote, or reused for another time, is another frame")
    func keyFollowsTheBuffer() throws {
        let lens = try Self.lens(side: 64, format: kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange, seed: 1)
        let other = try Self.lens(side: 64, format: kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange, seed: 1)
        let before = try key(1, [lens, nil])
        #expect(try key(1, [lens, nil]) == before)
        #expect(try key(1, [other, nil]) != before)
        #expect(try key(1.5, [lens, nil]) != before)
        #expect(try key(1, [nil, lens]) != before)
        try Self.fill(lens, seed: 9)
        #expect(try key(1, [lens, nil]) != before, "the surface's seed moved: new pixels")
    }

    // MARK: - The converted copy draws the same picture

    @Test("stitching from the converted copy draws what stitching from the lens frames draws", .stitchesOnGPU, arguments: [
        kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange,
        kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange,
        kCVPixelFormatType_32BGRA,
    ])
    func preparedMatchesDirect(format: OSType) throws {
        let recipe = try Self.recipe(.dualFisheye(.twoTracks(lens0: 1, lens1: 2), try Self.x5()))
        let lenses: [CVPixelBuffer?] = [try Self.lens(format: format, seed: 0), try Self.lens(format: format, seed: 90)]
        let projection = SphericalOutputProjection.viewport(Self.view)

        let direct = try Self.output()
        try recipe.render(lenses, through: projection, at: 0, into: direct)
        let prepared = try #require(try recipe.prepare(lenses, buffer: Self.halfFloatBuffer))
        let reused = try Self.output()
        try recipe.render(prepared, through: projection, at: 0, into: reused)

        let delta = Self.difference(direct, reused)
        #expect(delta.max <= 2 && delta.mean < 0.05, "max \(delta.max), mean \(delta.mean)")
        #expect(
            CVBufferCopyAttachment(reused, kCVImageBufferColorPrimariesKey, nil) as? String
                == CVBufferCopyAttachment(direct, kCVImageBufferColorPrimariesKey, nil) as? String
        )
    }

    @Test("a lens used twice is converted once, and a missing lens stays black", .stitchesOnGPU)
    func aliasesAndMissingLenses() throws {
        let format = kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange
        let recipe = try Self.recipe(.dualFisheye(.twoTracks(lens0: 1, lens1: 2), try Self.x5()))
        let lens = try Self.lens(format: format, seed: 30)
        let projection = SphericalOutputProjection.viewport(Self.view)
        for lenses in [[lens, lens], [lens, nil], [nil, lens]] as [[CVPixelBuffer?]] {
            var made = 0
            let prepared = try #require(try recipe.prepare(lenses) { width, height in
                made += 1
                return Self.halfFloatBuffer(width: width, height: height)
            })
            #expect(made == 1)
            let direct = try Self.output()
            try recipe.render(lenses, through: projection, at: 0, into: direct)
            let reused = try Self.output()
            try recipe.render(prepared, through: projection, at: 0, into: reused)
            let delta = Self.difference(direct, reused)
            #expect(delta.max <= 2 && delta.mean < 0.05, "max \(delta.max), mean \(delta.mean)")
        }
        #expect(try recipe.prepare([nil, nil], buffer: Self.halfFloatBuffer) == nil, "no lens: a black frame, nothing to keep")
    }

    // MARK: - The renderer

    @Test("the renderer keeps a paused frame's copy while it redraws it, draws the same pictures, and lets it go when idle", .stitchesOnGPU)
    func rendererReusesAndReleases() async throws {
        let format = kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange
        let recipe = try Self.recipe(.dualFisheye(.twoTracks(lens0: 1, lens1: 2), try Self.x5()))
        let lenses: [CVPixelBuffer?] = [try Self.lens(format: format, seed: 0), try Self.lens(format: format, seed: 90)]
        let frame = SphericalLensFrames(seconds: 3, lenses: lenses, recipe: recipe)
        // Comparing pictures may take seconds; that must not count as idling.
        let renderer = SphericalPreviewRenderer(idleRelease: 600)

        for step in 0..<4 {
            let view = SphericalView(yawDegrees: Double(step) * 9, pitchDegrees: -5)
            let expected = try Self.output()
            try SphericalPreviewRenderer.draw(frame, view: view, into: expected)
            let drawn = try Self.output()
            try renderer.drawForTesting(frame, view: view, into: drawn)
            let delta = Self.difference(expected, drawn)
            #expect(delta.max <= 2 && delta.mean < 0.05, "draw \(step): max \(delta.max), mean \(delta.mean)")
            #expect(renderer.holdsPreparedLenses == (step >= 1), "draw \(step)")
        }

        // A rewritten lens is a new frame: drawn from its pixels, not the copy.
        try Self.fill(try #require(lenses[0]), seed: 200)
        let expected = try Self.output()
        try SphericalPreviewRenderer.draw(frame, view: Self.view, into: expected)
        let drawn = try Self.output()
        try renderer.drawForTesting(frame, view: Self.view, into: drawn)
        #expect(Self.difference(expected, drawn).max <= 2)
        #expect(!renderer.holdsPreparedLenses)

        try renderer.drawForTesting(frame, view: Self.view, into: drawn)
        #expect(renderer.holdsPreparedLenses)

        let idling = SphericalPreviewRenderer(idleRelease: 1)
        try idling.drawForTesting(frame, view: Self.view, into: drawn)
        try idling.drawForTesting(frame, view: Self.view, into: drawn)
        #expect(idling.holdsPreparedLenses)
        let deadline = ContinuousClock.now + .seconds(30)
        while idling.holdsPreparedLenses, ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(50))
        }
        #expect(!idling.holdsPreparedLenses, "an idle renderer holds no lens copies")
    }
}
