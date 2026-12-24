//
//  SphericalGeometricInvariantTests.swift
//  Trimly360KitTests
//
//  Properties of the equirectangular stitch that hold whatever the source shows,
//  checked on the CPU reference and on the GPU kernel. A test that only compares one stitcher with
//  another passes when both make the same mistake, such as a clamp where the
//  picture should wrap at yaw ±180°. These tests ask the geometry instead:
//
//  1. Continuity across the seam. Reading a source that is smooth around the
//     whole circle just either side of longitude ±180° gives neighbouring
//     source pixels, not a flat run and a jump.
//  2. Rotation covariance. Looking `k` columns of longitude further round
//     shows what looking straight ahead shows in the source shifted `k`
//     columns — across the seam too.
//

import CoreImage
import Foundation
import Testing
@testable import Trimly360Kit

@Suite("Spherical geometric invariants")
struct SphericalGeometricInvariantTests {
    // MARK: - Sources

    /// A full-circle picture whose red is a sine of the longitude, one period
    /// round the circle with its zero at the seam: smooth and slanted right
    /// where ±180° meets, so a clamp there is a flat run and a jump. Constant
    /// down the columns, so no row can matter.
    private static func sineColumns(width: Int, height: Int) -> RGBATexture {
        var rgba = [UInt8](repeating: 255, count: width * height * 4)
        for j in 0..<height {
            for i in 0..<width {
                let red = 128 + 100 * sin(2 * Double.pi * (Double(i) + 0.5) / Double(width))
                rgba[(j * width + i) * 4] = UInt8(red.rounded())
                rgba[(j * width + i) * 4 + 1] = 128
                rgba[(j * width + i) * 4 + 2] = 128
            }
        }
        return RGBATexture(rgba: rgba, width: width, height: height)
    }

    /// `texture` with every row's columns moved `columns` to the left, round
    /// the circle: column c of the result is column c + `columns` of the source.
    private static func rotated(_ texture: RGBATexture, columns: Int) -> RGBATexture {
        var result = texture
        let width = texture.width
        for j in 0..<texture.height {
            for i in 0..<width {
                let from = (j * width + (i + columns) % width) * 4
                let to = (j * width + i) * 4
                for c in 0..<4 { result.rgba[to + c] = texture.rgba[from + c] }
            }
        }
        return result
    }

    private static func wrapped(degrees: Double) -> Double {
        let r = (degrees + 180).truncatingRemainder(dividingBy: 360)
        return (r < 0 ? r + 360 : r) - 180
    }

    private static let full = SphericalLayout.equirectangular(.full)

    private static func fullSampler(_ texture: RGBATexture) -> SphericalSampler {
        SphericalSampler(layout: full, tracks: [.init(id: 1, width: texture.width, height: texture.height)])!
    }

    // MARK: - 1. Continuity across the seam

    /// The red the CPU reference reads for longitude `lon` on the equator.
    private func red(_ texture: RGBATexture, lon: Double) -> Double {
        var colour = [0.0, 0.0, 0.0]
        let direction = SphericalMath.viewDirection(lon: lon, lat: 0)
        for sample in Self.fullSampler(texture).samples(for: direction) {
            ReferenceStitcher.addBilinear(texture, x: sample.x, y: sample.y, weight: sample.weight, into: &colour)
        }
        return colour[0]
    }

    @Test("the reference reads neighbouring source pixels either side of yaw ±180°, with no flat run and no jump")
    func referenceIsContinuousAcrossTheSeam() {
        let width = 64
        let texture = Self.sineColumns(width: width, height: 8)
        let pixel = 2 * Double.pi / Double(width)
        let steps = 48
        // Two source pixels of longitude, centred on the seam, walked in
        // equal steps; longitudes past +180° are the same direction as −180°…
        var reds: [Double] = []
        for k in 0...steps {
            let lon = Double.pi + (Double(k) / Double(steps) * 2 - 1) * pixel
            reds.append(red(texture, lon: lon > .pi ? lon - 2 * .pi : lon))
        }
        let differences = zip(reds, reds.dropFirst()).map { $1 - $0 }
        let typical = differences.map(abs).sorted()[differences.count / 2]
        #expect(typical > 0.1, "the walk should climb the slanted source")
        for (k, difference) in differences.enumerated() {
            #expect(difference > 0.8 * typical && difference < 1.2 * typical,
                    "step \(k) across the seam changes the red by \(difference), typically \(typical)")
        }
    }

    @Test("a direction exactly behind the camera is not black")
    func exactBackDirectionSeesTheSource() {
        let texture = Self.sineColumns(width: 64, height: 8)
        // Longitude +π exactly, the one the full circle's right edge belongs to
        let back = SphericalMath.viewDirection(lon: .pi, lat: 0)
        #expect(!Self.fullSampler(texture).samples(for: back).isEmpty)
        // Halfway between the last and the first column, whose reds sit at
        // 128 ∓ 100·sin(π/64)
        #expect(abs(red(texture, lon: .pi) - 128) < 1)
    }

    // MARK: - 2. Rotation covariance

    private static let covarianceViews: [SphericalView] = [
        SphericalView(yawDegrees: 20, pitchDegrees: 0, fovDegrees: 60),
        SphericalView(yawDegrees: -35, pitchDegrees: 25, fovDegrees: 90),
    ]

    /// The view the rotated source is seen through for `view` of the original:
    /// `columns` of a `width`-column source further round.
    private static func turned(_ view: SphericalView, columns: Int, width: Int) -> SphericalView {
        SphericalView(
            yawDegrees: wrapped(degrees: view.yawDegrees + Double(columns) * 360 / Double(width)),
            pitchDegrees: view.pitchDegrees, fovDegrees: view.fovDegrees
        )
    }

    @Test("the reference shows the same picture turned k columns as the source shifted k columns, seam included")
    func referenceIsRotationCovariant() {
        let width = 72, height = 36
        let texture = RGBATexture(rgba: PatternFrames.equirect(width: width, height: height), width: width, height: height)
        // 5° columns: 32 of them from yaw 20° and 43 from yaw -35° bring the view to the seam
        for (view, columns) in zip(Self.covarianceViews, [32, 43]) {
            let shifted = Self.rotated(texture, columns: columns)
            let direct = ReferenceStitcher.stitch(
                [texture], layout: Self.full, width: 64, height: 36,
                directions: .viewport(Self.turned(view, columns: columns, width: width))
            )
            let reference = ReferenceStitcher.stitch(
                [shifted], layout: Self.full, width: 64, height: 36, directions: .viewport(view)
            )
            let worst = zip(direct, reference).map { abs(Int($0) - Int($1)) }.max() ?? 0
            #expect(worst <= 2, "view \(view) turned \(columns) columns: worst pixel off by \(worst)")
        }
    }

    // MARK: - The GPU kernel

    private static func makeContext() -> CIContext {
        CIContext(options: [.workingColorSpace: NSNull(), .outputColorSpace: NSNull(), .cacheIntermediates: false])
    }

    private func gpu(_ texture: RGBATexture, view: SphericalView, width: Int, height: Int) throws -> [UInt8] {
        let image = CIImage(
            bitmapData: Data(texture.rgba), bytesPerRow: texture.width * 4,
            size: CGSize(width: texture.width, height: texture.height), format: .RGBA8, colorSpace: nil
        )
        let stitched = try SphericalKernel.stitch(
            [image], parameters: SphericalKernelParameters(layout: .equirectangular(.full)),
            projection: .viewport(view), width: width, height: height
        )
        var bytes = [UInt8](repeating: 0, count: width * height * 4)
        Self.makeContext().render(
            stitched, toBitmap: &bytes, rowBytes: width * 4,
            bounds: CGRect(x: 0, y: 0, width: width, height: height), format: .RGBA8, colorSpace: nil
        )
        return bytes
    }

    private func worstChannelDifference(_ a: [UInt8], _ b: [UInt8]) -> Int {
        var worst = 0
        for at in stride(from: 0, to: a.count, by: 4) {
            for c in 0..<3 { worst = max(worst, abs(Int(a[at + c]) - Int(b[at + c]))) }
        }
        return worst
    }

    @Test("the kernel shows the same picture turned k columns as the source shifted k columns, seam included", .stitchesOnGPU)
    func kernelIsRotationCovariant() throws {
        let width = 72, height = 36
        let texture = RGBATexture(rgba: PatternFrames.equirect(width: width, height: height), width: width, height: height)
        for (view, columns) in zip(Self.covarianceViews, [32, 43]) {
            let direct = try gpu(texture, view: Self.turned(view, columns: columns, width: width), width: 64, height: 36)
            let reference = try gpu(Self.rotated(texture, columns: columns), view: view, width: 64, height: 36)
            let worst = worstChannelDifference(direct, reference)
            #expect(worst <= 3, "view \(view) turned \(columns) columns: worst channel off by \(worst)")
        }
    }

    @Test("a close view of the seam is the same on the kernel as on the reference, and not a clamp", .stitchesOnGPU)
    func kernelAgreesWithReferenceAtTheSeam() throws {
        let width = 64
        let texture = Self.sineColumns(width: width, height: 8)
        // Straight back, as far in as the zoom goes
        let view = SphericalView(yawDegrees: 180, pitchDegrees: 0, fovDegrees: 30)
        let cpu = ReferenceStitcher.stitch(
            [texture], layout: Self.full, width: 96, height: 54, directions: .viewport(view)
        )
        let kernel = try gpu(texture, view: view, width: 96, height: 54)
        #expect(worstChannelDifference(kernel, cpu) <= 3)
        // The middle row climbs from left to right through the seam: a clamp
        // would flatten it for half a source pixel (about 6 output pixels).
        let row = 27
        let reds = (0..<96).map { Int(kernel[(row * 96 + $0) * 4]) }
        var plateau = 1, longest = 1
        for i in 1..<reds.count {
            plateau = reds[i] == reds[i - 1] ? plateau + 1 : 1
            longest = max(longest, plateau)
        }
        #expect(longest <= 3, "the kernel holds one value for \(longest) pixels in a row")
    }
}
