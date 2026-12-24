//
//  LensProjection.swift
//  Trimly360Kit
//
//  From a direction of the sphere to a pixel of a lens: the lens poses and
//  the three lens models (Mei, equidistant, Kannala-Brandt), ported function
//  by function from raw360-formats `lib/src/dual_fisheye_math.dart` (MIT).
//  The Insta360 pose convention (`lensPose`, `mirroredRoll`) follows what
//  GyroView measured against Insta360 Studio (MIT, Copyright (c) 2026 Bubo²);
//  `djiLensRotation` is OSVplat's `world_to_cam` without its final mirroring
//  (MIT, Copyright (c) 2026 Piotr Godlewski). See THIRD_PARTY_NOTICES.md.
//
//  Angles of a calibration are degrees; the rotation helpers take radians.
//  Renderers transcribe the lens models into their shaders (`LensModel` has the
//  formulas), so a change here changes what they have to draw.
//

import Foundation

nonisolated enum LensProjection {
    /// Largest angle off the optical axis, in degrees, a lens of an Insta360
    /// camera is read at: the image circle of the X3 ends about there (the
    /// Mei model of a real X3 puts 100° 2886 canvas pixels off centre, in a
    /// half square of 2976).
    static let insta360MaxTheta = 100.0

    /// The angle off axis, in degrees, the radius of an equidistant lens (V1
    /// strings) is given at.
    static let equidistantRadiusDegrees = 100.0

    /// The blend of the two Insta360 lenses runs between these angles off
    /// axis, in degrees: one lens alone up to 85, the other alone past 95.
    static let insta360BlendStart = 85.0
    static let insta360BlendEnd = 95.0

    /// The Osmo 360: its image circle ends a little past 94°, and its lenses
    /// overlap less than those of an Insta360.
    static let djiMaxTheta = 94.0
    static let djiBlendStart = 87.0
    static let djiBlendEnd = 93.0

    // MARK: - Poses

    /// The roll of a lens as the body-to-lens rotation takes it. The
    /// calibration strings give it mirrored about the nearest quarter turn:
    /// the sensors of the X3 are mounted sideways (a roll near 90°), and
    /// GyroView measured against Studio, on the X3, X5 and X6, that the roll
    /// as written turns the picture the wrong way.
    static func mirroredRoll(_ rollDegrees: Double) -> Double {
        2 * (rollDegrees / 90).rounded() * 90 - rollDegrees
    }

    /// The rotation from the body frame to the frame of lens `index` (0 or
    /// 1), whose z is its optical axis and whose x and y follow the columns
    /// and the rows of its square: Rz(mirrored roll) · Rx(180° for lens 1) ·
    /// Rx(pitch) · Ry(yaw). Lens 1 looks the other way, turned about x.
    static func lensPose(_ lens: Lens, index: Int) -> Mat3 {
        let degree = SphericalMath.degree
        return Mat3.rotationZ(mirroredRoll(lens.roll) * degree)
            * Mat3.rotationX(180 * Double(index) * degree)
            * Mat3.rotationX(lens.pitch * degree)
            * Mat3.rotationY(lens.yaw * degree)
    }

    /// The rotations from the view to the frame of each lens of
    /// `calibration`, levelled by its gravity: what a shader needs with the
    /// lenses' intrinsics. A lens that gives its rotation whole
    /// (`Lens.viewToLens`, a DJI lens) is the upright camera's, and is
    /// levelled by the first frame's gravity when the probe read it
    /// (`djiMount`); the others are posed the Insta360 way, levelled by
    /// `LensCalibration.downBody`.
    static func viewToLens(_ calibration: LensCalibration) -> [Mat3] {
        let body = Leveling.bodyFrame(down: calibration.downBody)
        let mount = djiMount(calibration)
        return calibration.lenses.enumerated().map { index, lens in
            guard let whole = lens.viewToLens else { return lensPose(lens, index: index) * body }
            return calibration.gravity == .imu ? whole * djiViewToWorld.transposed * mount : whole
        }
    }

    /// The rotation from the view into an Osmo 360's IMU frame: `djiViewToWorld`
    /// for an upright camera, or when the file had no attitude to level by
    /// (`gravity == .none`); else the view levelled by the gravity at the start
    /// of the recording (`downBody`, in the IMU frame), its forward kept on the lens axis laid level. An upright camera is levelled
    /// to exactly `djiViewToWorld`.
    static func djiMount(_ calibration: LensCalibration) -> Mat3 {
        guard calibration.gravity == .imu, let down = SphericalMath.normalized(calibration.downBody) else { return djiViewToWorld }
        return Leveling.levelled(djiViewToWorld, down: down)
    }

    // MARK: - Lens models

    /// Where the unit direction `d`, in the frame of `lens`, lands on the
    /// calibration canvas with the unified camera model of Mei (V3 and V6
    /// strings): the direction is projected from a point `xi` behind the
    /// centre of the unit sphere, then goes through a radial (k1 to k5, the
    /// last two from V6 strings only) and a tangential (p1, p2) distortion.
    /// Nil `maxTheta` degrees off axis and beyond, or for a lens without the
    /// Mei intrinsics.
    static func mei(_ lens: Lens, _ d: Vec3, maxTheta: Double = insta360MaxTheta) -> CanvasPoint? {
        guard let xi = lens.xi, let fx = lens.fx, let fy = lens.fy,
              SphericalMath.offAxisDegrees(d) < maxTheta else { return nil }
        let depth = d.z + xi
        guard depth > 1e-6 else { return nil }
        let mx = d.x / depth
        let my = d.y / depth
        let r2 = mx * mx + my * my
        let radial = 1 + r2 * (lens.k1 + r2 * (lens.k2 + r2 * (lens.k3 + r2 * (lens.k4 + r2 * lens.k5))))
        let dx = radial * mx + 2 * lens.p1 * mx * my + lens.p2 * (r2 + 2 * mx * mx)
        let dy = radial * my + lens.p1 * (r2 + 2 * my * my) + 2 * lens.p2 * mx * my
        return CanvasPoint(fx * dx + lens.cx, fy * dy + lens.cy)
    }

    /// Where `d` lands with an equidistant fisheye (V1 strings): the distance
    /// to the centre grows with the angle off axis, `Lens.radius` at
    /// `equidistantRadiusDegrees`. Nil `maxTheta` degrees off axis and beyond,
    /// or without a radius.
    static func equidistant(_ lens: Lens, _ d: Vec3, maxTheta: Double = insta360MaxTheta) -> CanvasPoint? {
        let theta = SphericalMath.offAxisDegrees(d)
        guard let radius = lens.radius, theta < maxTheta else { return nil }
        let planar = (d.x * d.x + d.y * d.y).squareRoot()
        if planar < 1e-12 { return CanvasPoint(lens.cx, lens.cy) }
        let r = radius * theta / equidistantRadiusDegrees
        return CanvasPoint(lens.cx + r * d.x / planar, lens.cy + r * d.y / planar)
    }

    /// Where `d` lands with the polynomial fisheye of Kannala and Brandt (DJI
    /// Osmo 360): the distance to the centre is θ(1 + k1θ² + … + k5θ¹⁰), θ
    /// the angle off axis in radians, times the focal lengths. Nil past
    /// `maxTheta` degrees off axis, or without focal lengths.
    static func kannalaBrandt(_ lens: Lens, _ d: Vec3, maxTheta: Double = djiMaxTheta) -> CanvasPoint? {
        let thetaDegrees = SphericalMath.offAxisDegrees(d)
        guard let fx = lens.fx, let fy = lens.fy, thetaDegrees < maxTheta else { return nil }
        let theta = thetaDegrees * SphericalMath.degree
        let t2 = theta * theta
        let thetaD = theta * (1 + t2 * (lens.k1 + t2 * (lens.k2 + t2 * (lens.k3 + t2 * (lens.k4 + t2 * lens.k5)))))
        let planar = (d.x * d.x + d.y * d.y).squareRoot()
        if planar < 1e-12 { return CanvasPoint(lens.cx, lens.cy) }
        return CanvasPoint(lens.cx + fx * thetaD * d.x / planar, lens.cy + fy * thetaD * d.y / planar)
    }

    /// Where `d` lands on the canvas for a lens of `model`, read up to
    /// `maxTheta` degrees off its axis.
    static func project(_ model: LensModel, _ lens: Lens, _ d: Vec3, maxTheta: Double) -> CanvasPoint? {
        switch model {
        case .mei: mei(lens, d, maxTheta: maxTheta)
        case .equidistant: equidistant(lens, d, maxTheta: maxTheta)
        case .kannalaBrandt: kannalaBrandt(lens, d, maxTheta: maxTheta)
        }
    }

    // MARK: - DJI

    /// The rotation from the view frame (x right, y down, z forward) to the
    /// world frame of a DJI calibration (x forward along the axis of the front
    /// lens, y left, z up): view right is world −y, view down world −z, view
    /// forward world +x.
    static let djiViewToWorld = Mat3([0, 0, 1, -1, 0, 0, 0, -1, 0])

    /// The rotation from the world frame of a DJI calibration to the frame of
    /// a lens of `yaw`, `pitch` and `roll` degrees (DewarpParams of the camd
    /// box), whose rows are the lens x, y and optical axis in the world frame:
    /// azimuth yaw, elevation 90 − pitch for the axis, x level and to its
    /// right, then turned by the roll about the axis. OSVplat's `world_to_cam`
    /// without its last mirroring, which flips the picture in this
    /// right-handed view frame (checked on a real Osmo 360 file).
    static func djiLensRotation(yaw: Double, pitch: Double, roll: Double) -> Mat3 {
        let degree = SphericalMath.degree
        let az = yaw * degree
        let el = (90 - pitch) * degree
        let z = Vec3(cos(el) * cos(az), cos(el) * sin(az), sin(el))
        let x = SphericalMath.normalized(Vec3(sin(az), -cos(az), 0)) ?? Vec3(0, -1, 0)
        let y = Vec3(z.y * x.z - z.z * x.y, z.z * x.x - z.x * x.z, z.x * x.y - z.y * x.x)
        let c = cos(roll * degree), s = sin(roll * degree)
        return Mat3(rows: c * x + s * y, -s * x + c * y, z)
    }
}
