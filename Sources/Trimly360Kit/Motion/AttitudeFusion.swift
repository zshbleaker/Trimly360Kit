//
//  AttitudeFusion.swift
//  Trimly360Kit
//
//  A camera's attitude from its raw gyroscope and accelerometer, for a camera
//  that records only those (Insta360). The gyroscope is integrated sample by
//  sample; its drift in tilt is pulled back towards the accelerometer's
//  gravity (Mahony's complementary filter, proportional and integral), and
//  only while the accelerometer reads about 1 g — a jolt is not gravity. The
//  integral term learns the gyroscope's bias in tilt, which the
//  proportional term alone would leave as a standing tilt of bias / gain
//  (0.3°/s → 1°). Heading has nothing to correct it, and
//  needs nothing: stabilization looks at the attitude relative to its own
//  smoothed copy, where a slow drift cancels.
//
//  The world frame is the camera's frame at the first sample. Gravity in it
//  is the accelerometer averaged over the first seconds, each reading turned
//  back into that frame by the gyroscope first, so a camera already moving
//  when recording starts does not begin with a tilted "down"; readings far
//  from the usual 1 g are left out.
//
//  Pure logic: Foundation and simd only.
//

import Foundation
import simd

nonisolated enum AttitudeFusion {
    /// How hard the accelerometer pulls the tilt back, rad/s per radian of
    /// error: a time constant of about three seconds, slow enough that a
    /// walking camera's sway is not taken for gravity.
    static let correctionGain = 0.3
    /// How fast the integral term learns the bias, rad/s² per radian: the
    /// loop about critically damped with `correctionGain` (Kp² / 4 ≈ 0.0225).
    static let integralGain = 0.02
    /// The largest bias the integral term holds, rad/s (≈ 2°/s): a MEMS
    /// gyroscope's is a fraction of that, and the bound keeps a long jolt
    /// from winding it up.
    static let maximumBias = 0.035
    /// The accelerometer stands for gravity only within this share of its usual length.
    static let gravityTolerance = 0.15
    /// A gap between samples longer than this is not integrated across.
    static let maximumStep = 0.1
    /// Seconds of accelerometer averaged for the world's gravity. Long enough
    /// for the sway of a walk to average out; short enough that the
    /// gyroscope's own drift, turning the readings back, stays far below a degree.
    static let gravityWindow = 2.0

    /// One sample: source seconds, the accelerometer (any unit, the camera's
    /// frame) and the gyroscope (radians a second, the same frame).
    typealias Reading = (time: Double, accelerometer: Vec3, gyroscope: Vec3)

    /// The attitude of `count` readings, in time order, `reading(i)` giving
    /// the i-th (so a long recording is fused from its bytes without a copy;
    /// the closure may throw — a chunk that cannot be read ends the fusion),
    /// read in order but for the first readings, which the gravity estimate
    /// takes first and the integration then takes again,
    /// kept at most `outputRate` times a second. Nil without two usable
    /// readings or a gravity to start from.
    static func track(count: Int, outputRate: Double, reading: (Int) throws -> Reading) rethrows -> SphericalMotionTrack? {
        guard count >= 2 else { return nil }
        let first = try reading(0)
        guard let gravity = try initialDown(count: count, reading: reading) else { return nil }

        let spacing = outputRate > 0 ? 1 / outputRate : 0
        var attitude = simd_quatd(ix: 0, iy: 0, iz: 0, r: 1)
        var integral = Vec3(0, 0, 0)
        var samples = [SphericalMotionTrack.Sample(time: first.time, attitude: attitude)]
        var previousTime = first.time
        for index in 1..<count {
            let sample = try reading(index)
            let dt = sample.time - previousTime
            previousTime = sample.time
            guard dt.isFinite, dt > 0, dt <= maximumStep, isFinite(sample.gyroscope) else { continue }
            var rate = sample.gyroscope
            if isGravity(sample.accelerometer, length: gravity.length),
               let measured = SphericalMath.normalized(-sample.accelerometer) {
                let predicted = simd_act(attitude.inverse, gravity.down)
                let error = simd_cross(measured, predicted)
                integral += error * (integralGain * dt)
                let held = simd_length(integral)
                if held > maximumBias { integral *= maximumBias / held }
                rate += error * correctionGain
            }
            rate += integral
            let angle = simd_length(rate) * dt
            if angle > 0 {
                attitude = simd_normalize(attitude * simd_quatd(angle: angle, axis: rate / simd_length(rate)))
            }
            if sample.time - samples[samples.count - 1].time >= spacing || index == count - 1 {
                samples.append(SphericalMotionTrack.Sample(time: sample.time, attitude: attitude))
            }
        }
        return SphericalMotionTrack(samples: samples, worldDown: gravity.down)
    }

    /// Gravity in the camera's frame at the first reading, and the usual
    /// length of a reading: the median length over `gravityWindow`, then the
    /// mean of the readings within `gravityTolerance` of it, each turned into
    /// the first reading's frame by the gyroscope integrated so far. At least
    /// eight readings are taken however short the window. Nil without one.
    private static func initialDown(count: Int, reading: (Int) throws -> Reading) rethrows -> (down: Vec3, length: Double)? {
        let first = try reading(0)
        var window: [(accelerometer: Vec3, toFirst: simd_quatd)] = []
        var toFirst = simd_quatd(ix: 0, iy: 0, iz: 0, r: 1)
        var previousTime = first.time
        for index in 0..<count {
            let sample = try reading(index)
            guard sample.time - first.time <= gravityWindow || window.count < 8 else { break }
            let dt = sample.time - previousTime
            previousTime = sample.time
            if index > 0, dt.isFinite, dt > 0, dt <= maximumStep, isFinite(sample.gyroscope) {
                let speed = simd_length(sample.gyroscope)
                if speed > 0 {
                    toFirst = simd_normalize(toFirst * simd_quatd(angle: speed * dt, axis: sample.gyroscope / speed))
                }
            }
            let length = simd_length(sample.accelerometer)
            guard length.isFinite, length > 0 else { continue }
            window.append((sample.accelerometer, toFirst))
        }
        guard !window.isEmpty else { return nil }
        let lengths = window.map { simd_length($0.accelerometer) }.sorted()
        let usual = lengths[lengths.count / 2]
        var sum = Vec3(0, 0, 0)
        for entry in window where isGravity(entry.accelerometer, length: usual) {
            sum += simd_act(entry.toFirst, entry.accelerometer)
        }
        guard let down = SphericalMath.normalized(-sum) else { return nil }
        return (down, usual)
    }

    /// Whether `accelerometer` reads about `length`: gravity, not a jolt.
    private static func isGravity(_ accelerometer: Vec3, length: Double) -> Bool {
        let measured = simd_length(accelerometer)
        return measured.isFinite && abs(measured - length) <= gravityTolerance * length
    }

    private static func isFinite(_ v: Vec3) -> Bool { v.x.isFinite && v.y.isFinite && v.z.isFinite }
}
