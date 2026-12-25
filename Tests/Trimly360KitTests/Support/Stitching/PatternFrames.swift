//
//  PatternFrames.swift
//  Trimly360KitTests
//
//  Synthetic inputs of raw 360° videos for the stitch tests: a pattern known
//  in every direction of the sphere, drawn into each lens texture or EAC
//  track by *inverse* mapping (every texture pixel back to its direction), so
//  that stitching the textures back must give the pattern again. The
//  unprojections are the inverses of `LensProjection`, solved numerically;
//  they exist only here. Ported from raw360-formats
//  `test/fixtures/{dual_fisheye_frames,raw_frames}.dart` (MIT, see
//  THIRD_PARTY_NOTICES.md).
//

import TrimlyMediaKitTestSupport
import Foundation
import Testing
@testable import Trimly360Kit

nonisolated enum PatternFrames {
    /// The colour of the test pattern in the view direction `v`: smooth,
    /// without seam anywhere on the sphere, yet with a few cycles per radian,
    /// so that a pixel off shows.
    static func colour(_ v: Vec3) -> [Double] {
        [
            128 + 100 * sin(3 * v.x + 2 * v.y),
            128 + 100 * sin(2 * v.y - 3 * v.z),
            128 + 100 * sin(4 * v.z + v.x),
        ]
    }

    private static func write(_ colour: [Double], into rgba: inout [UInt8], at: Int) {
        for c in 0..<3 { rgba[at + c] = UInt8(min(max(colour[c].rounded(), 0), 255)) }
        rgba[at + 3] = 255
    }

    /// The RGBA pixels of the pattern as an equirectangular picture.
    static func equirect(width: Int, height: Int) -> [UInt8] {
        var rgba = [UInt8](repeating: 0, count: width * height * 4)
        for j in 0..<height {
            for i in 0..<width {
                write(colour(SphericalMath.directionForEquirect(i: i, j: j, width: width, height: height)), into: &rgba, at: (j * width + i) * 4)
            }
        }
        return rgba
    }

    // MARK: - Unprojections

    /// The unit direction, in the frame of `lens`, that the Mei model projects
    /// to canvas pixel (u, v): the distortion undone by fixed-point iteration,
    /// then the point lifted onto the unit sphere. Nil where no direction
    /// lands there.
    static func meiUnproject(_ lens: Lens, _ u: Double, _ v: Double, maxTheta: Double = LensProjection.insta360MaxTheta) -> Vec3? {
        guard let xi = lens.xi, let fx = lens.fx, let fy = lens.fy else { return nil }
        let distortedX = (u - lens.cx) / fx
        let distortedY = (v - lens.cy) / fy
        var mx = distortedX
        var my = distortedY
        for _ in 0..<80 {
            let r2 = mx * mx + my * my
            let radial = 1 + r2 * (lens.k1 + r2 * (lens.k2 + r2 * (lens.k3 + r2 * (lens.k4 + r2 * lens.k5))))
            let dx = 2 * lens.p1 * mx * my + lens.p2 * (r2 + 2 * mx * mx)
            let dy = lens.p1 * (r2 + 2 * my * my) + 2 * lens.p2 * mx * my
            mx = (distortedX - dx) / radial
            my = (distortedY - dy) / radial
        }
        let r2 = mx * mx + my * my
        let root = 1 + (1 - xi * xi) * r2
        guard root >= 0 else { return nil }
        let factor = (xi + root.squareRoot()) / (1 + r2)
        let d = Vec3(factor * mx, factor * my, factor - xi)
        guard let back = LensProjection.mei(lens, d, maxTheta: maxTheta),
              abs(back.x - u) <= 0.01, abs(back.y - v) <= 0.01 else { return nil }
        return d
    }

    /// The unit direction that the equidistant model projects to canvas pixel (u, v).
    static func equidistantUnproject(_ lens: Lens, _ u: Double, _ v: Double) -> Vec3? {
        guard let radius = lens.radius else { return nil }
        let dx = u - lens.cx
        let dy = v - lens.cy
        let r = (dx * dx + dy * dy).squareRoot()
        if r < 1e-9 { return Vec3(0, 0, 1) }
        let theta = r / radius * LensProjection.equidistantRadiusDegrees * SphericalMath.degree
        return Vec3(sin(theta) * dx / r, sin(theta) * dy / r, cos(theta))
    }

    /// The unit direction that the Kannala-Brandt model projects to canvas
    /// pixel (u, v): theta solved from the distorted radius by Newton's method
    /// from theta = radius, 30 iterations. Nil where it does not settle within
    /// 1e-10, or past `maxTheta` degrees.
    static func kannalaBrandtUnproject(_ lens: Lens, _ u: Double, _ v: Double, maxTheta: Double = LensProjection.djiMaxTheta) -> Vec3? {
        guard let fx = lens.fx, let fy = lens.fy else { return nil }
        let a = (u - lens.cx) / fx
        let b = (v - lens.cy) / fy
        let rho = (a * a + b * b).squareRoot()
        if rho < 1e-12 { return Vec3(0, 0, 1) }
        func thetaD(_ theta: Double) -> Double {
            let t2 = theta * theta
            return theta * (1 + t2 * (lens.k1 + t2 * (lens.k2 + t2 * (lens.k3 + t2 * (lens.k4 + t2 * lens.k5)))))
        }
        var theta = rho
        for _ in 0..<30 {
            let t2 = theta * theta
            let slope = 1 + t2 * (3 * lens.k1 + t2 * (5 * lens.k2 + t2 * (7 * lens.k3 + t2 * (9 * lens.k4 + t2 * 11 * lens.k5))))
            theta -= (thetaD(theta) - rho) / slope
        }
        guard theta.isFinite, theta >= 0, abs(thetaD(theta) - rho) <= 1e-10, theta / SphericalMath.degree < maxTheta else { return nil }
        return Vec3(sin(theta) * a / rho, sin(theta) * b / rho, cos(theta))
    }

    private static func unproject(_ calibration: LensCalibration, _ lens: Lens, _ u: Double, _ v: Double) -> Vec3? {
        switch calibration.model {
        case .mei: meiUnproject(lens, u, v, maxTheta: calibration.maxTheta)
        case .equidistant: equidistantUnproject(lens, u, v)
        case .kannalaBrandt: kannalaBrandtUnproject(lens, u, v, maxTheta: calibration.maxTheta)
        }
    }

    // MARK: - Textures

    private static let leveledX3 = Task<(LensCalibration, [RGBATexture])?, Never> {
        guard var calibration = Insta360Calibration.parseV3(Insta360Stub.x3OffsetV3) else { return nil }
        calibration.downBody = Leveling.downBodyFromAccelerometer(Insta360Stub.x3Accelerometer)
        let textures = (0..<2).map { lensTexture(calibration, lensIndex: $0, side: 256) }
        return (calibration, textures)
    }

    /// Reuse the same immutable pixels across suites. Initialize them off the
    /// main actor so the numerical unprojection doesn't delay other tests.
    static func leveledX3LensPair() async throws -> (LensCalibration, [RGBATexture]) {
        let pair = await leveledX3.value
        return try #require(pair)
    }

    @concurrent
    static func lensPair(_ calibration: LensCalibration, side: Int) async -> [RGBATexture] {
        (0..<2).map { lensTexture(calibration, lensIndex: $0, side: side) }
    }

    /// The RGBA pixels of a dual fisheye frame of 2·square × square drawn with
    /// `calibration` (lens 0 in the left square) from the pattern: black where
    /// the lens sees nothing, or past `maxTheta` off its axis.
    static func dualFisheye(_ calibration: LensCalibration, square: Int) -> RGBATexture {
        let width = 2 * square
        var rgba = [UInt8](repeating: 0, count: width * square * 4)
        let scale = Double(square) / calibration.canvasSquare
        let viewToBody = Leveling.bodyFrame(down: calibration.downBody).transposed
        let bodyToLens = (0..<2).map { LensProjection.lensPose(calibration.lenses[$0], index: $0).transposed }
        for y in 0..<square {
            for x in 0..<width {
                let index = x < square ? 0 : 1
                let lens = calibration.lenses[index]
                let u = (Double(x) + 0.5) / scale
                let v = (Double(y) + 0.5) / scale
                let at = (y * width + x) * 4
                rgba[at + 3] = 255
                guard let d = unproject(calibration, lens, u, v), SphericalMath.offAxisDegrees(d) < calibration.maxTheta else { continue }
                write(colour(viewToBody.apply(bodyToLens[index].apply(d))), into: &rgba, at: at)
            }
        }
        return RGBATexture(rgba: rgba, width: width, height: square)
    }

    /// The RGBA texture of lens `lensIndex` of `calibration` alone, `side`
    /// pixels square: the frame rect of the lens on the canvas scaled to
    /// `side`, each pixel the colour of the pattern in its view direction;
    /// black where the lens sees nothing or past `maxTheta`.
    static func lensTexture(_ calibration: LensCalibration, lensIndex: Int, side: Int) -> RGBATexture {
        var rgba = [UInt8](repeating: 0, count: side * side * 4)
        let rect = calibration.frameRect(ofLens: lensIndex)!
        let lens = calibration.lenses[lensIndex]
        let lensToView = LensProjection.viewToLens(calibration)[lensIndex].transposed
        for y in 0..<side {
            for x in 0..<side {
                let u = rect.x + (Double(x) + 0.5) * rect.width / Double(side)
                let v = rect.y + (Double(y) + 0.5) * rect.height / Double(side)
                let at = (y * side + x) * 4
                rgba[at + 3] = 255
                guard let d = unproject(calibration, lens, u, v), SphericalMath.offAxisDegrees(d) < calibration.maxTheta else { continue }
                write(colour(lensToView.apply(d)), into: &rgba, at: at)
            }
        }
        return RGBATexture(rgba: rgba, width: side, height: side)
    }

    /// The RGBA track `texture` (0 or 1) of the EAC layout of `geometry`, each
    /// pixel the colour of the pattern in the view direction of its face
    /// column and row, turned from the camera frame into the view frame by
    /// `viewToCamera` transposed.
    static func eacTrack(_ geometry: GoProEACGeometry, texture: Int, viewToCamera: Mat3) -> RGBATexture {
        let width = geometry.trackWidth
        let face = geometry.face
        let f = Double(face)
        let half = Double(geometry.half)
        let cameraToView = viewToCamera.transposed
        var rgba = [UInt8](repeating: 0, count: width * face * 4)
        for py in 0..<face {
            for px in 0..<width {
                let slot = px < geometry.middle ? 0 : (px < geometry.right ? 1 : 2)
                let x = Double(px) + 0.5
                let col: Double
                if slot == 1 {
                    col = x - Double(geometry.middle)
                } else {
                    let local = x - (slot == 0 ? 0 : Double(geometry.right))
                    col = local < half ? local : local - half + (f - half)
                }
                let row = Double(py) + 0.5
                let axes = GoProEACGeometry.faces.first { $0.texture == texture && $0.slot == slot }!
                let u = tan((col / f * 2 - 1) * .pi / 4)
                let v = tan((row / f * 2 - 1) * .pi / 4)
                let c = axes.forward + u * axes.right + v * axes.down
                let length = (c.x * c.x + c.y * c.y + c.z * c.z).squareRoot()
                write(colour(cameraToView.apply(c / length)), into: &rgba, at: (py * width + px) * 4)
            }
        }
        return RGBATexture(rgba: rgba, width: width, height: face)
    }

    // MARK: - Errors

    /// Mean absolute difference per channel between the RGBA pixels of an
    /// equirectangular picture and the pattern, in levels of 255.
    static func meanPatternError(_ rgba: [UInt8], width: Int, height: Int, every step: Int = 1) -> Double {
        var sum = 0.0, count = 0
        for j in stride(from: 0, to: height, by: step) {
            for i in stride(from: 0, to: width, by: step) {
                let expected = colour(SphericalMath.directionForEquirect(i: i, j: j, width: width, height: height))
                let at = (j * width + i) * 4
                count += 3
                for c in 0..<3 { sum += abs(Double(rgba[at + c]) - expected[c]) }
            }
        }
        return sum / Double(count)
    }

    /// Mean absolute difference per channel between the RGBA pixels of a
    /// viewport picture rendered for `view` and the pattern.
    static func meanPatternError(
        _ rgba: [UInt8], width: Int, height: Int, view: SphericalView, halfWidthScale: Double = 1
    ) -> Double {
        var sum = 0.0
        let directions = SphericalDirections.viewport(view, halfWidthScale: halfWidthScale)
        for j in 0..<height {
            for i in 0..<width {
                let expected = colour(directions.direction(i: i, j: j, width: width, height: height))
                let at = (j * width + i) * 4
                for c in 0..<3 { sum += abs(Double(rgba[at + c]) - expected[c]) }
            }
        }
        return sum / Double(width * height * 3)
    }
}

extension SphericalOutputProjection {
    /// The CPU reference's directions for the same output as the kernel's.
    var directions: SphericalDirections {
        switch self {
        case let .viewport(view, halfWidthScale): .viewport(view, halfWidthScale: halfWidthScale)
        case .equirectangular: .equirectangular
        }
    }
}
