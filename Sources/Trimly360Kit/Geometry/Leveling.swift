//
//  Leveling.swift
//  Trimly360Kit
//
//  Gravity and the levelled body frame of an Insta360 camera, after
//  raw360-formats `dual_fisheye_math.dart` (MIT) and what GyroView measured
//  (MIT, Copyright (c) 2026 Bubo²): the axes of the IMU, and the forward
//  direction Insta360 Studio opens a picture with. See THIRD_PARTY_NOTICES.md.
//
//  The body of the camera has x to the right, y down and z along the optical
//  axis of lens 0 (the left half of a side-by-side frame).
//

import Foundation

nonisolated enum Leveling {
    /// Gravity in the body frame of an upright camera: the lenses face the
    /// horizon, sideways. What a file without IMU data is taken as.
    static let uprightDown = Vec3(1, 0, 0)

    /// The direction of gravity in the body frame from the mean of the
    /// accelerometer of an Insta360 camera, in any unit (at rest it measures
    /// the reaction to gravity, which points up). The IMU of the X3, and of
    /// the X4 Air, X5 and X6 as GyroView measured them, has body x = IMU x,
    /// body y = IMU z and body z = −IMU y. Without a usable accelerometer the
    /// camera is taken as upright.
    static func downBodyFromAccelerometer(_ accelerometer: Vec3?) -> Vec3 {
        guard let accelerometer, let a = SphericalMath.normalized(accelerometer) else { return uprightDown }
        // Gravity is opposite to what the accelerometer measures
        return Vec3(-a.x, -a.z, a.y)
    }

    /// The rotation from the view to the body frame, levelled by `down` (the
    /// direction of gravity in the body frame): its columns are the right,
    /// down and forward axes of the view in the body frame. Forward is the
    /// axis of lens 1 (body −z) laid level, where Insta360 Studio opens a
    /// picture. Lens 1 pointing straight up or down has no level direction:
    /// body x stands in then.
    static func bodyFrame(down: Vec3) -> Mat3 {
        let down = SphericalMath.normalized(down) ?? uprightDown
        let lens1Axis = Vec3(0, 0, -1)
        let bodyX = Vec3(1, 0, 0)
        func level(_ axis: Vec3) -> Vec3? {
            SphericalMath.normalized(axis - down * (axis * down).sum())
        }
        let forward = level(lens1Axis) ?? level(bodyX) ?? Vec3(0, 0, -1)
        let right = Vec3(
            down.y * forward.z - down.z * forward.y,
            down.z * forward.x - down.x * forward.z,
            down.x * forward.y - down.y * forward.x
        )
        return Mat3(columns: right, down, forward)
    }

    /// `frame` (view → world, columns right, down, forward) turned so its
    /// down is `down` and its forward is its own laid level; looking straight
    /// up or down, the top of the picture stands in for forward. Keeps the
    /// handedness of `frame`: a GoPro's image frame has y up. A single pose:
    /// a camera's start levelling (`LensProjection.djiMount`) and the first
    /// frame of horizon lock. Past straight up or down it faces the other
    /// way, so a recording is levelled by `HorizonHeadings`, which follows it.
    static func levelled(_ frame: Mat3, down: Vec3) -> Mat3 {
        func level(_ axis: Vec3) -> Vec3? {
            SphericalMath.normalized(axis - down * (axis * down).sum())
        }
        let forwardAxis = frame.column(2)
        let top = frame.column(1) * ((forwardAxis * down).sum() > 0 ? -1 : 1)
        guard let forward = level(forwardAxis) ?? level(top) else { return frame }
        return levelled(frame, down: down, forward: forward)
    }

    /// The frame with down `down` and forward `forward` (unit, level), with
    /// the handedness of `frame`.
    static func levelled(_ frame: Mat3, down: Vec3, forward: Vec3) -> Mat3 {
        var right = Vec3(
            down.y * forward.z - down.z * forward.y,
            down.z * forward.x - down.x * forward.z,
            down.x * forward.y - down.y * forward.x
        )
        if frame.determinant < 0 { right = -right }
        return Mat3(columns: right, down, forward)
    }
}
