//
//  SphericalSupersamplingTests.swift
//  Trimly360KitTests
//
//  One bilinear sample per output pixel is nearest-neighbour minification for a
//  still or an export much smaller than its source: shimmer and moiré. They render
//  at about the source's angular resolution and shrink with Lanczos
//  (`SphericalSupersampling`, `SphericalFrameRecipe.supersamples`); a player does
//  not.
//

@_spi(Trimly360Kit) import TrimlyMediaKit
import CoreImage
import CoreVideo
import Foundation
import Testing
@testable import Trimly360Kit

@Suite("Spherical supersampling")
struct SphericalSupersamplingTests {
    // MARK: - Factor

    @Test("output pixels per radian at the centre: a pinhole's half width, the sphere's 2π")
    func outputDensity() {
        #expect(Approx.equal(SphericalSupersampling.outputPixelsPerRadian(.equirectangular, width: 7680), 7680 / (2 * .pi), tolerance: 1e-9))
        #expect(Approx.equal(SphericalSupersampling.outputPixelsPerRadian(.viewport(.front), width: 1920), 960, tolerance: 1e-9))
        #expect(Approx.equal(SphericalSupersampling.outputPixelsPerRadian(.viewport(.front, halfWidthScale: 0.5), width: 960), 960, tolerance: 1e-9))
        // Stereographic at the widest zoom: ξ = 1 doubles the angle per unit of plane.
        let widest = SphericalView(fovDegrees: ViewportProjection.maximumZoomDegrees)
        let projection = widest.projection
        #expect(Approx.equal(
            SphericalSupersampling.outputPixelsPerRadian(.viewport(widest), width: 1000),
            1000 / (2 * projection.halfWidth * (1 + projection.xi)), tolerance: 1e-9
        ))
    }

    @Test("no supersampling up to 1.5×, the ratio beyond it, within the factor and pixel caps")
    func factor() {
        // The player's 1920 viewport of an 8K lens at 90°: about 1:1.
        #expect(SphericalSupersampling.factor(sourcePixelsPerRadian: 1222, projection: .viewport(.front), width: 1920, height: 1080) == 1)
        #expect(SphericalSupersampling.factor(sourcePixelsPerRadian: 960 * 1.5, projection: .viewport(.front), width: 1920, height: 1080) == 1)
        // A 160-wide filmstrip frame of the same lens: 15×, capped at 8.
        #expect(SphericalSupersampling.factor(sourcePixelsPerRadian: 1222, projection: .viewport(.front), width: 160, height: 90) == 8)
        // Half an 8K sphere's width: 2×, within the 8192 × 4096 budget.
        #expect(Approx.equal(
            SphericalSupersampling.factor(sourcePixelsPerRadian: 7680 / (2 * .pi), projection: .equirectangular, width: 3840, height: 1920),
            2, tolerance: 1e-9
        ))
        // A 1080p sphere: 4× wanted, the budget allows ≈ 4.27.
        let efficiency = SphericalSupersampling.factor(
            sourcePixelsPerRadian: 7680 / (2 * .pi), projection: .equirectangular, width: 1920, height: 960
        )
        #expect(Approx.equal(efficiency, 4, tolerance: 1e-9))
        // Degenerate inputs never supersample.
        #expect(SphericalSupersampling.factor(sourcePixelsPerRadian: 0, projection: .equirectangular, width: 64, height: 32) == 1)
        #expect(SphericalSupersampling.factor(sourcePixelsPerRadian: .nan, projection: .equirectangular, width: 64, height: 32) == 1)
        #expect(SphericalSupersampling.factor(sourcePixelsPerRadian: 1000, projection: .equirectangular, width: 0, height: 0) == 1)
        let size = SphericalSupersampling.size(width: 3840, height: 1920, factor: 2)
        #expect(size.width * size.height <= Int(SphericalSupersampling.maximumPixels))
        #expect(SphericalSupersampling.size(width: 100, height: 50, factor: 1) == (100, 50))
    }

    @Test("each layout's source density per pixel of texture width")
    func sourceDensity() throws {
        #expect(Approx.equal(SphericalKernelParameters(layout: .equirectangular(.full)).sourcePixelsPerRadian(textureWidth: 7680), 7680 / (2 * .pi), tolerance: 1e-9))
        // The front half is π wide.
        #expect(Approx.equal(SphericalKernelParameters(layout: .equirectangular(.frontHalf)).sourcePixelsPerRadian(textureWidth: 3840), 3840 / .pi, tolerance: 1e-9))
        let geometry = GoProEACGeometry(trackWidth: 4096, trackHeight: 1344)
        let eac = SphericalKernelParameters(layout: .goProEAC(geometry, faceTracks: FaceTrackPair(first: 1, second: 2)))
        #expect(Approx.equal(eac.sourcePixelsPerRadian(textureWidth: 4096), 2 * 1344 / .pi, tolerance: 1e-9))
        // A side-by-side frame holds both lenses: half the density per pixel
        // of its (twice as wide) texture, the same per lens pixel.
        let calibration = try #require(Insta360Calibration.parseV3(Insta360Stub.x3OffsetV3))
        let two = SphericalKernelParameters(layout: .dualFisheye(.twoTracks(lens0: 1, lens1: 2), calibration))
        let side = SphericalKernelParameters(layout: .dualFisheye(.sideBySide(trackID: 1), calibration))
        #expect(two.sourceAngularDensity > 0)
        #expect(Approx.equal(side.sourcePixelsPerRadian(textureWidth: 2000), two.sourcePixelsPerRadian(textureWidth: 1000), tolerance: 1e-9))
        #expect(two.sourcePixelsPerRadian(textureWidth: 0) == 0)
    }

    @Test("one calibration has one density, and one supersampled size, in one track or two")
    func densityIsThePackingsAlike() throws {
        var x5 = try #require(Insta360Calibration.parseV6(Insta360Stub.x5OffsetV6))
        x5.window = SensorWindow(sourceWidth: 5376, sourceHeight: 5376, width: 5312, height: 5312)
        // Pixels per radian per pixel of a lens's own texture, recorded.
        let cases: [(LensCalibration, Double)] = [
            (try #require(Insta360Calibration.parseV3(Insta360Stub.x3OffsetV3)), 0.26371494130074713),
            (x5, 0.29548782579481303),
            (try #require(Insta360Calibration.parseV1(Insta360Stub.x3OffsetV1)), 0.27972893106766744),
            (try #require(DJICamdBox.parseRecords(Data(DJIOSVStub.camdRecords()))).calibration, 0.2729231834411621),
        ]
        for (calibration, density) in cases {
            let two = SphericalKernelParameters(layout: .dualFisheye(.twoTracks(lens0: 7, lens1: 3), calibration))
            let side = SphericalKernelParameters(layout: .dualFisheye(.sideBySide(trackID: 5), calibration))
            #expect(Approx.equal(two.sourceAngularDensity, density, tolerance: 1e-15))
            // The same lens pixels: a 2880 square of its own, or half of a 5760 frame.
            let perLens = two.sourcePixelsPerRadian(textureWidth: 2880)
            #expect(side.sourcePixelsPerRadian(textureWidth: 5760) == perLens)
            func size(_ source: Double) -> (width: Int, height: Int) {
                SphericalSupersampling.size(width: 640, height: 360, factor: SphericalSupersampling.factor(
                    sourcePixelsPerRadian: source, projection: .viewport(.front), width: 640, height: 360
                ))
            }
            #expect(size(perLens) == size(side.sourcePixelsPerRadian(textureWidth: 5760)))
            #expect(size(perLens).width > 640)
        }
    }

    // MARK: - Rendering

    /// Columns 1999 wide, one lit in three: a sphere detail far finer than a
    /// 256-wide whole-sphere output, whose ideal picture is a flat grey.
    private static func stripes() -> (rgba: [UInt8], width: Int, height: Int) {
        let width = 1999, height = 64
        var rgba = [UInt8](repeating: 255, count: width * height * 4)
        for y in 0..<height {
            for x in 0..<width where x % 3 != 0 {
                let at = (y * width + x) * 4
                rgba[at] = 0; rgba[at + 1] = 0; rgba[at + 2] = 0
            }
        }
        return (rgba, width, height)
    }

    private func pixelBuffer(width: Int, height: Int, bgra: [UInt8]? = nil) throws -> CVPixelBuffer {
        var buffer: CVPixelBuffer?
        let attributes = [kCVPixelBufferIOSurfacePropertiesKey as String: [String: Int]()] as CFDictionary
        CVPixelBufferCreate(nil, width, height, kCVPixelFormatType_32BGRA, attributes, &buffer)
        let pixels = try #require(buffer)
        if let bgra {
            CVPixelBufferLockBaseAddress(pixels, [])
            let base = try #require(CVPixelBufferGetBaseAddress(pixels)).assumingMemoryBound(to: UInt8.self)
            let rowBytes = CVPixelBufferGetBytesPerRow(pixels)
            for y in 0..<height {
                for x in 0..<width * 4 { base[y * rowBytes + x] = bgra[y * width * 4 + x] }
            }
            CVPixelBufferUnlockBaseAddress(pixels, [])
        }
        return pixels
    }

    /// Standard deviation of the green channel over the middle rows — zero
    /// for the ideal flat grey.
    private func spread(_ buffer: CVPixelBuffer) throws -> Double {
        CVPixelBufferLockBaseAddress(buffer, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
        let base = try #require(CVPixelBufferGetBaseAddress(buffer)).assumingMemoryBound(to: UInt8.self)
        let rowBytes = CVPixelBufferGetBytesPerRow(buffer)
        let width = CVPixelBufferGetWidth(buffer), height = CVPixelBufferGetHeight(buffer)
        var values: [Double] = []
        for y in height / 4..<height * 3 / 4 {
            for x in 0..<width { values.append(Double(base[y * rowBytes + x * 4 + 1])) }
        }
        let mean = values.reduce(0, +) / Double(values.count)
        return (values.reduce(0) { $0 + ($1 - mean) * ($1 - mean) } / Double(values.count)).squareRoot()
    }

    private func render(supersamples: Bool) throws -> CVPixelBuffer {
        let source = Self.stripes()
        let lens = try pixelBuffer(width: source.width, height: source.height, bgra: source.rgba)
        let output = try pixelBuffer(width: 256, height: 128)
        let recipe = SphericalFrameRecipe(
            parameters: SphericalKernelParameters(layout: .equirectangular(.full)),
            viewportTangentScale: 1,
            configuration: .sdr(context: CIContext(options: [.workingColorSpace: NSNull(), .outputColorSpace: NSNull(), .cacheIntermediates: false])),
            supersamples: supersamples
        )
        try recipe.render([lens], through: .equirectangular, at: 0, into: output)
        return output
    }

    @Test("a still or export far smaller than its source shrinks with a filter instead of aliasing", .stitchesOnGPU)
    func shrinkingDoesNotAlias() throws {
        let aliased = try spread(render(supersamples: false))
        let filtered = try spread(render(supersamples: true))
        #expect(aliased > 40, "the plain stitch point-samples the stripes: spread \(aliased)")
        #expect(filtered < 8, "the supersampled stitch is close to flat grey: spread \(filtered)")
    }
}
