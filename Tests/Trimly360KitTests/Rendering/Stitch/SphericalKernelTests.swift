//
//  SphericalKernelTests.swift
//  Trimly360KitTests
//
//  The GPU stitch against the CPU reference: the same pattern textures, stitched
//  by `SphericalKernel` on the GPU and by `ReferenceStitcher` on the CPU, must
//  agree to within bilinear rounding — for each lens model, both fisheye sources,
//  the GoPro EAC tracks, a stitched equirectangular input, whole-sphere and
//  viewport outputs. Rendered without colour management, so the kernel's
//  arithmetic is compared on the same code values the CPU reads.
//

import TrimlyMediaKitTestSupport
@_spi(Trimly360Kit) import TrimlyMediaKit
import CoreImage
import Foundation
import Testing
@testable import Trimly360Kit

@Suite("Spherical GPU kernel", .stitchesOnGPU)
struct SphericalKernelTests {
    private static let side = 256

    /// A context per render that leaves code values alone: what the kernel
    /// computes is what is read back. Per render because one context shared
    /// by the suite's parallel tests, fed `CIImage(bitmapData:)` textures,
    /// handed some renders a flat picture unrelated to their inputs (measured
    /// on macOS 27.2: the EAC cases failed only beside the other tests, never
    /// alone, with or without `cacheIntermediates`). Compositions feed pixel
    /// buffers, which `SphericalCompositorTests` covers.
    private static func makeContext() -> CIContext {
        CIContext(options: [.workingColorSpace: NSNull(), .outputColorSpace: NSNull(), .cacheIntermediates: false])
    }

    private func image(_ texture: RGBATexture) -> CIImage {
        CIImage(
            bitmapData: Data(texture.rgba), bytesPerRow: texture.width * 4,
            size: CGSize(width: texture.width, height: texture.height), format: .RGBA8, colorSpace: nil
        )
    }

    private func rgba(_ image: CIImage, width: Int, height: Int) -> [UInt8] {
        var bytes = [UInt8](repeating: 0, count: width * height * 4)
        Self.makeContext().render(
            image, toBitmap: &bytes, rowBytes: width * 4,
            bounds: CGRect(x: 0, y: 0, width: width, height: height), format: .RGBA8, colorSpace: nil
        )
        return bytes
    }

    /// Mean absolute difference per colour channel, in levels of 255, and the
    /// share of channels more than 8 levels apart.
    private func difference(_ a: [UInt8], _ b: [UInt8]) -> (mean: Double, outliers: Double) {
        var sum = 0.0
        var outliers = 0
        var count = 0
        for at in stride(from: 0, to: a.count, by: 4) {
            for c in 0..<3 {
                let d = abs(Double(a[at + c]) - Double(b[at + c]))
                sum += d
                if d > 8 { outliers += 1 }
                count += 1
            }
        }
        return (sum / Double(count), Double(outliers) / Double(count))
    }

    private func gpu(
        _ textures: [RGBATexture], layout: SphericalLayout, projection: SphericalOutputProjection,
        width: Int, height: Int
    ) throws -> [UInt8] {
        let stitched = try SphericalKernel.stitch(
            textures.map(image), parameters: SphericalKernelParameters(layout: layout),
            projection: projection, width: width, height: height
        )
        return rgba(stitched, width: width, height: height)
    }

    private func x3() throws -> LensCalibration {
        var calibration = try #require(Insta360Calibration.parseV3(Insta360Stub.x3OffsetV3))
        calibration.downBody = Leveling.downBodyFromAccelerometer(Insta360Stub.x3Accelerometer)
        return calibration
    }

    private static let projections: [SphericalOutputProjection] = [
        .equirectangular,
        .viewport(SphericalView()),
        .viewport(SphericalView(yawDegrees: 90, pitchDegrees: 20, fovDegrees: 60)),
        .viewport(SphericalView(yawDegrees: -170, pitchDegrees: -40, fovDegrees: 110)),
        // Past the pinhole: half-way to stereographic, and tiny planet
        .viewport(SphericalView(yawDegrees: 30, pitchDegrees: 10, fovDegrees: 200)),
        .viewport(SphericalView(yawDegrees: 0, pitchDegrees: -90, fovDegrees: 300)),
        .viewport(SphericalView(yawDegrees: 45, fovDegrees: 280), halfWidthScale: 0.3164),
    ]

    /// GPU and CPU stitch of a two-track fisheye pair agree for `projection`.
    private func expectTwoTrackAgreement(_ calibration: LensCalibration, _ label: String) throws {
        let textures = (0..<2).map { PatternFrames.lensTexture(calibration, lensIndex: $0, side: Self.side) }
        let layout = SphericalLayout.dualFisheye(.twoTracks(lens0: 1, lens1: 2), calibration)
        for projection in Self.projections {
            let (width, height) = projection == .equirectangular ? (512, 256) : (192, 108)
            let cpu = ReferenceStitcher.stitch(textures, layout: layout, width: width, height: height, directions: projection.directions)
            let gpu = try gpu(textures, layout: layout, projection: projection, width: width, height: height)
            let diff = difference(gpu, cpu)
            #expect(diff.mean < 0.75, "\(label) \(projection): GPU vs CPU mean \(diff.mean)")
            #expect(diff.outliers < 0.002, "\(label) \(projection): \(diff.outliers) of channels off by > 8")
        }
    }

    @Test("Mei lenses of an X3, two tracks: the GPU stitch is the CPU stitch")
    func meiTwoTracks() throws {
        try expectTwoTrackAgreement(try x3(), "X3 V3")
    }

    @Test("Mei V6 lenses through a sensor window (X5): the window maps onto the whole texture on both sides")
    func meiV6Window() throws {
        var calibration = try #require(Insta360Calibration.parseV6(Insta360Stub.x5OffsetV6))
        calibration.window = SensorWindow(sourceWidth: 5376, sourceHeight: 5376, width: 5312, height: 5312)
        calibration.lenses[0].k4 = 1000 * Insta360Stub.x5K4
        calibration.lenses[1].k5 = 1000 * Insta360Stub.x5K5
        try expectTwoTrackAgreement(calibration, "X5 V6")
    }

    @Test("Kannala-Brandt lenses of an Osmo 360 placed by their quaternions")
    func kannalaBrandt() throws {
        let calibration = try #require(DJICamdBox.parseRecords(Data(DJIOSVStub.camdRecords()))).calibration
        #expect(calibration.model == .kannalaBrandt)
        try expectTwoTrackAgreement(calibration, "Osmo 360")
    }

    @Test("equidistant lenses (V1 strings)")
    func equidistant() throws {
        var calibration = try #require(Insta360Calibration.parseV1(Insta360Stub.x3OffsetV1))
        calibration.downBody = Leveling.downBodyFromAccelerometer(Insta360Stub.x3Accelerometer)
        #expect(calibration.model == .equidistant)
        try expectTwoTrackAgreement(calibration, "X3 V1")
    }

    @Test("a side-by-side frame reads each lens from its half of one texture, never across the middle")
    func sideBySide() throws {
        let calibration = try x3()
        let frame = PatternFrames.dualFisheye(calibration, square: 128)
        let layout = SphericalLayout.dualFisheye(.sideBySide(trackID: 1), calibration)
        let parameters = SphericalKernelParameters(layout: layout)
        #expect(parameters.textureTrackIDs == [1, 1])
        let cpu = ReferenceStitcher.stitch([frame], layout: layout, width: 256, height: 128)
        let gpu = try gpu([frame, frame], layout: layout, projection: .equirectangular, width: 256, height: 128)
        let diff = difference(gpu, cpu)
        #expect(diff.mean < 0.75, "mean \(diff.mean)")
        #expect(PatternFrames.meanPatternError(gpu, width: 256, height: 128) < 1.5)
    }

    @Test("the lenses swapped or the textures swapped show: the kernel really uses the poses")
    func swappedLensesShow() throws {
        let calibration = try x3()
        let textures = (0..<2).map { PatternFrames.lensTexture(calibration, lensIndex: $0, side: Self.side) }
        let layout = SphericalLayout.dualFisheye(.twoTracks(lens0: 1, lens1: 2), calibration)
        let right = try gpu(textures, layout: layout, projection: .equirectangular, width: 256, height: 128)
        let swapped = try gpu(textures.reversed(), layout: layout, projection: .equirectangular, width: 256, height: 128)
        let rightError = PatternFrames.meanPatternError(right, width: 256, height: 128)
        #expect(rightError < 1.5)
        #expect(PatternFrames.meanPatternError(swapped, width: 256, height: 128) > 10 * rightError)
    }

    @Test("the two EAC tracks of a GoPro keep the view upright on both MAX models")
    func eac() throws {
        for geometry in [GoProEACGeometry(trackWidth: 208, trackHeight: 64), GoProEACGeometry(trackWidth: 4096, trackHeight: 1344)] {
            // Exercise the MAX's real 1344-pixel face geometry over smaller
            // textures, so the test also covers decoded-frame scaling.
            let small = geometry.face == 1344 ? GoProEACGeometry(trackWidth: 4096 / 8, trackHeight: 1344 / 8) : geometry
            // Author the scene in the face table's documented x-right,
            // y-up frame, independently of the production orientation. Using
            // geometry.viewToCamera here would hide a wrong roll: the fixture
            // and the renderer would apply the same incorrect transform.
            let cameraFrame = Mat3([1, 0, 0, 0, -1, 0, 0, 0, 1])
            let textures = (0..<2).map { PatternFrames.eacTrack(small, texture: $0, viewToCamera: cameraFrame) }
            let layout = SphericalLayout.goProEAC(geometry, faceTracks: FaceTrackPair(first: 1, second: 6))
            #expect(SphericalKernelParameters(layout: layout).textureTrackIDs == [1, 6])
            for projection in Self.projections {
                let (width, height) = projection == .equirectangular ? (512, 256) : (192, 108)
                let cpu = ReferenceStitcher.stitch(textures, layout: layout, width: width, height: height, directions: projection.directions)
                let gpu = try gpu(textures, layout: layout, projection: projection, width: width, height: height)
                let diff = difference(gpu, cpu)
                let patternGPU: Double, patternCPU: Double
                if case let .viewport(view, scale) = projection {
                    patternGPU = PatternFrames.meanPatternError(gpu, width: width, height: height, view: view, halfWidthScale: scale)
                    patternCPU = PatternFrames.meanPatternError(cpu, width: width, height: height, view: view, halfWidthScale: scale)
                } else {
                    patternGPU = PatternFrames.meanPatternError(gpu, width: width, height: height)
                    patternCPU = PatternFrames.meanPatternError(cpu, width: width, height: height)
                }
                #expect(diff.mean < 0.75, "EAC \(geometry.face) \(projection): mean \(diff.mean) patternGPU \(patternGPU) patternCPU \(patternCPU)")
                #expect(diff.outliers < 0.002, "EAC \(geometry.face) \(projection): outliers \(diff.outliers)")
                #expect(patternGPU < 1.5, "EAC \(geometry.face) \(projection): scene orientation error \(patternGPU)")
            }
        }
    }

    @Test("a stitched equirectangular input, whole and cropped to the front half")
    func equirectangularInput() throws {
        let full = RGBATexture(rgba: PatternFrames.equirect(width: 256, height: 128), width: 256, height: 128)
        for (bounds, texture) in [(EquirectBounds.full, full), (EquirectBounds.frontHalf, RGBATexture(rgba: frontHalf(), width: 128, height: 128))] {
            let layout = SphericalLayout.equirectangular(bounds)
            for projection in Self.projections {
                let (width, height) = projection == .equirectangular ? (256, 128) : (192, 108)
                let cpu = ReferenceStitcher.stitch([texture], layout: layout, width: width, height: height, directions: projection.directions)
                let gpu = try gpu([texture], layout: layout, projection: projection, width: width, height: height)
                let diff = difference(gpu, cpu)
                #expect(diff.mean < 0.75, "equirect \(bounds) \(projection): mean \(diff.mean)")
                #expect(diff.outliers < 0.002, "equirect \(bounds) \(projection): outliers \(diff.outliers)")
            }
        }
    }

    private func frontHalf() -> [UInt8] {
        var half = [UInt8](repeating: 0, count: 128 * 128 * 4)
        for j in 0..<128 {
            for i in 0..<128 {
                let lon = ((Double(i) + 0.5) / 128 - 0.5) * .pi
                let lat = .pi / 2 - (Double(j) + 0.5) / 128 * .pi
                let colour = PatternFrames.colour(SphericalMath.viewDirection(lon: lon, lat: lat))
                let at = (j * 128 + i) * 4
                for c in 0..<3 { half[at + c] = UInt8(min(max(colour[c].rounded(), 0), 255)) }
                half[at + 3] = 255
            }
        }
        return half
    }

    /// `texture` as a BGRA pixel buffer, as a decoder delivers frames.
    private func pixelBuffer(_ texture: RGBATexture) throws -> CVPixelBuffer {
        var buffer: CVPixelBuffer?
        let attributes = [kCVPixelBufferIOSurfacePropertiesKey as String: [String: Int]()] as CFDictionary
        CVPixelBufferCreate(nil, texture.width, texture.height, kCVPixelFormatType_32BGRA, attributes, &buffer)
        let pixels = try #require(buffer)
        CVPixelBufferLockBaseAddress(pixels, [])
        let base = try #require(CVPixelBufferGetBaseAddress(pixels)).assumingMemoryBound(to: UInt8.self)
        let rowBytes = CVPixelBufferGetBytesPerRow(pixels)
        for y in 0..<texture.height {
            for x in 0..<texture.width {
                let from = (y * texture.width + x) * 4
                let to = y * rowBytes + x * 4
                base[to] = texture.rgba[from + 2]
                base[to + 1] = texture.rgba[from + 1]
                base[to + 2] = texture.rgba[from]
                base[to + 3] = texture.rgba[from + 3]
            }
        }
        CVPixelBufferUnlockBaseAddress(pixels, [])
        return pixels
    }

    @Test("one shared context stitches pixel-buffer textures of different layouts concurrently, each right")
    func sharedContextConcurrent() async throws {
        // Compositors of one colour and lens size share one context, and preview, export and stills render at
        // once.
        let shared = CIContext(options: [.workingColorSpace: NSNull(), .outputColorSpace: NSNull()])
        let calibration = try x3()
        let lensTextures = (0..<2).map { PatternFrames.lensTexture(calibration, lensIndex: $0, side: Self.side) }
        let geometry = GoProEACGeometry(trackWidth: 208, trackHeight: 64)
        let eacTextures = (0..<2).map { PatternFrames.eacTrack(geometry, texture: $0, viewToCamera: geometry.viewToCamera) }
        let view = SphericalView(yawDegrees: 90, pitchDegrees: 20, fovDegrees: 60)
        let fisheye = SphericalLayout.dualFisheye(.twoTracks(lens0: 1, lens1: 2), calibration)
        let eac = SphericalLayout.goProEAC(geometry, faceTracks: FaceTrackPair(first: 1, second: 2))
        let cases: [(textures: [RGBATexture], layout: SphericalLayout, expected: [UInt8])] = [
            (lensTextures, fisheye,
             ReferenceStitcher.stitch(lensTextures, layout: fisheye, width: 192, height: 108, directions: .viewport(view))),
            (eacTextures, eac,
             ReferenceStitcher.stitch(eacTextures, layout: eac, width: 192, height: 108, directions: .viewport(view))),
        ]
        let buffers = try cases.map { try $0.textures.map(pixelBuffer) }
        let expected = cases.map(\.expected)
        nonisolated(unsafe) let unsafeBuffers = buffers
        let results = await withTaskGroup(of: (Int, [UInt8]?).self) { group in
            for round in 0..<24 {
                let index = round % cases.count
                let layout = cases[index].layout
                group.addTask {
                    let images = unsafeBuffers[index].map { CIImage(cvPixelBuffer: $0) }
                    guard let stitched = try? SphericalKernel.stitch(
                        images, parameters: SphericalKernelParameters(layout: layout),
                        projection: .viewport(view), width: 192, height: 108
                    ) else { return (index, nil) }
                    var bytes = [UInt8](repeating: 0, count: 192 * 108 * 4)
                    shared.render(stitched, toBitmap: &bytes, rowBytes: 192 * 4,
                                  bounds: CGRect(x: 0, y: 0, width: 192, height: 108), format: .RGBA8, colorSpace: nil)
                    return (index, bytes)
                }
            }
            var all: [(Int, [UInt8]?)] = []
            for await result in group { all.append(result) }
            return all
        }
        #expect(results.count == 24)
        for (index, bytes) in results {
            let rendered = try #require(bytes)
            let diff = difference(rendered, expected[index])
            #expect(diff.mean < 0.75, Comment(rawValue: "case \(index): mean \(diff.mean)"))
        }
    }

    @Test("a texture count that does not match the layout is an error, not a crash")
    func wrongTextureCount() throws {
        let layout = SphericalLayout.equirectangular(.full)
        let texture = RGBATexture(rgba: [UInt8](repeating: 255, count: 16), width: 2, height: 2)
        #expect(throws: SphericalKernelError.self) {
            _ = try SphericalKernel.stitch(
                [image(texture), image(texture)], parameters: SphericalKernelParameters(layout: layout),
                projection: .equirectangular, width: 4, height: 2
            )
        }
    }
}
