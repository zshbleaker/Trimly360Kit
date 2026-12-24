//
//  SphericalMotionTrackTests.swift
//  Trimly360KitTests
//
//  The attitude track: how it cleans, interpolates, smooths and thins its
//  samples, and what it says past its ends.
//

import Foundation
import simd
import Testing
@testable import Trimly360Kit

@Suite("Spherical motion track")
struct SphericalMotionTrackTests {
    private static let degree = Double.pi / 180

    private static func about(_ axis: Vec3, _ degrees: Double) -> simd_quatd {
        simd_quatd(angle: degrees * degree, axis: simd_normalize(axis))
    }

    private static func track(
        duration: Double = 4, rate: Double = 100, worldDown: Vec3 = Vec3(0, 1, 0),
        _ attitude: (Double) -> simd_quatd
    ) -> SphericalMotionTrack {
        let samples = stride(from: 0.0, through: duration, by: 1 / rate).map {
            SphericalMotionTrack.Sample(time: $0, attitude: attitude($0))
        }
        return SphericalMotionTrack(samples: samples, worldDown: worldDown)!
    }

    /// The angle between two rotations, in degrees.
    private static func angle(_ a: Mat3, _ b: Mat3) -> Double {
        let r = a.transposed * b
        let cosine = min(1, max(-1, (r.m00 + r.m11 + r.m22 - 1) / 2))
        return acos(cosine) / degree
    }

    @Test("a track sorts its samples, drops broken and repeated times, and keeps one hemisphere")
    func trackCleansItsSamples() throws {
        let q = Self.about(Vec3(0, 1, 0), 30)
        let track = try #require(SphericalMotionTrack(samples: [
            .init(time: 2, attitude: simd_quatd(vector: -q.vector)),
            .init(time: .nan, attitude: q),
            .init(time: 0, attitude: simd_quatd(ix: 0, iy: 0, iz: 0, r: 2)),
            .init(time: 1, attitude: simd_quatd(vector: .zero)),
            .init(time: 0, attitude: q),
        ], worldDown: Vec3(0, 3, 0)))
        #expect(track.samples.map(\.time) == [0, 2])
        #expect(simd_dot(track.samples[0].attitude.vector, track.samples[1].attitude.vector) > 0)
        #expect(track.worldDown == Vec3(0, 1, 0))
        #expect(SphericalMotionTrack(samples: [.init(time: 0, attitude: q)], worldDown: Vec3(0, 1, 0)) == nil)
        #expect(SphericalMotionTrack(samples: track.samples, worldDown: .zero) == nil)
    }

    @Test("the attitude between two samples is their spherical interpolation, the ends held outside")
    func interpolation() {
        let track = Self.track(duration: 1, rate: 1) { Self.about(Vec3(0, 0, 1), 90 * $0) }
        #expect(Self.angle(track.rotation(at: 0.5), Mat3.rotationZ(45 * Self.degree)) < 1e-9)
        #expect(Self.angle(track.rotation(at: -3), .identity) < 1e-9)
        #expect(Self.angle(track.rotation(at: 9), Mat3.rotationZ(90 * Self.degree)) < 1e-9)
    }

    @Test("smoothing takes the shake out and follows a steady turn without lag")
    func smoothing() {
        // A 20°/s pan with ±4° of 8 Hz shake on top.
        let track = Self.track(duration: 8) {
            Self.about(Vec3(0, 1, 0), 20 * $0 + 4 * sin(2 * .pi * 8 * $0))
        }
        let smoothed = track.smoothed(timeConstant: SphericalMotionData.smoothingTimeConstant)
        for t in stride(from: 2.5, through: 5.5, by: 0.37) {
            let pan = Mat3.rotationY(20 * t * Self.degree)
            #expect(Self.angle(smoothed.rotation(at: t), pan) < 0.6, "t=\(t)")
        }
    }

    /// A spin fast enough that the low-pass falls more than half a turn
    /// behind (400°/s × 0.6 s = 240°): a shortest-arc slerp would then
    /// turn the smoothed camera back the other way.
    @Test("smoothing follows a spin whose lag passes half a turn, never turning back")
    func smoothingFollowsAFastSpin() {
        let rate = 400.0
        let track = Self.track(duration: 10) { Self.about(Vec3(0, 1, 0), rate * $0) }
        let smoothed = track.smoothed(timeConstant: SphericalMotionData.smoothingTimeConstant)
        // Four time constants and more from either end, where the filter
        // starting from rest has settled (240° · e^(−4 / 0.6) ≈ 0.3°).
        for t in stride(from: 4.0, through: 6.0, by: 0.23) {
            let spin = Mat3.rotationY(rate * t * Self.degree)
            #expect(Self.angle(smoothed.rotation(at: t), spin) < 1, "t=\(t)")
        }
        // Frame to frame the smoothed camera keeps turning one way.
        for (a, b) in zip(smoothed.samples, smoothed.samples.dropFirst()) where a.time >= 1 && b.time <= 9 {
            let step = simd_inverse(a.attitude) * b.attitude
            let signed = step.real < 0 ? -step.imag.y : step.imag.y
            #expect(signed > 0, "t=\(b.time) turned back")
        }
    }

    @Test("decimation keeps at most the rate asked for, and the last sample")
    func decimation() {
        let track = Self.track(duration: 1, rate: 1000) { Self.about(Vec3(1, 0, 0), $0) }
        let kept = track.decimated(maximumRate: 100)
        #expect(kept.samples.count <= 102)
        #expect(kept.endTime == track.endTime)
    }

    @Test("a complete track knows every finite time, a truncated one none past its end")
    func attitudeIfCovered() throws {
        let complete = Self.track(duration: 1, rate: 10) { Self.about(Vec3(0, 0, 1), 90 * $0) }
        let cut = try #require(SphericalMotionTrack(samples: complete.samples, worldDown: complete.worldDown, isTruncated: true))
        let end = complete.endTime
        for track in [complete, cut] {
            for time in [-3, 0, 0.33, end] {
                let known = try #require(track.attitudeIfCovered(at: time))
                #expect(known.vector == track.attitude(at: time).vector, "t=\(time)")
            }
            #expect(track.attitudeIfCovered(at: -3)?.vector == track.samples[0].attitude.vector)
            #expect(track.attitudeIfCovered(at: end)?.vector == track.samples.last?.attitude.vector)
            for time in [Double.nan, .infinity, -.infinity] {
                #expect(track.attitudeIfCovered(at: time) == nil, "t=\(time)")
            }
        }
        #expect(complete.attitudeIfCovered(at: end + 100)?.vector == complete.samples.last?.attitude.vector)
        #expect(cut.attitudeIfCovered(at: end.nextUp) == nil)
        #expect(cut.attitudeIfCovered(at: end + 100) == nil)
    }
}
