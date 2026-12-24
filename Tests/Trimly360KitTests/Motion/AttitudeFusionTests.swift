//
//  AttitudeFusionTests.swift
//  Trimly360KitTests
//
//  The two ways a simpler fusion goes wrong: with a proportional term alone a
//  gyroscope bias leaves a standing tilt of bias / gain, and with the world's
//  gravity from the first half second's raw accelerometer mean a camera that
//  moves as recording starts begins with a tilted "down". Synthetic IMUs at
//  200 Hz, gravity (0, −1, 0) in the world, accelerometer reading "up".
//

import Foundation
import simd
import Testing
@testable import Trimly360Kit

@Suite("Attitude fusion")
struct AttitudeFusionTests {
    private static let rate = 200.0
    private static let worldDown = Vec3(0, -1, 0)
    private static let degree = Double.pi / 180

    /// Readings of a camera whose attitude (camera → world) at t is a roll of
    /// `roll(t)` radians about z, with `bias` added to the gyroscope.
    private static func readings(
        seconds: Double, bias: Vec3 = Vec3(0, 0, 0), roll: (Double) -> Double, rollRate: (Double) -> Double
    ) -> [AttitudeFusion.Reading] {
        let count = Int(seconds * rate)
        return (0..<count).map { index in
            let t = Double(index) / rate
            let attitude = simd_quatd(angle: roll(t), axis: Vec3(0, 0, 1))
            let downInCamera = simd_act(attitude.inverse, worldDown)
            return (time: t, accelerometer: -downInCamera * 9.81, gyroscope: Vec3(0, 0, rollRate(t)) + bias)
        }
    }

    /// Degrees between the fused "down" in the camera's frame and the true one.
    private static func tiltError(_ track: SphericalMotionTrack, sample: SphericalMotionTrack.Sample, roll: Double) -> Double {
        let fused = simd_act(sample.attitude.inverse, track.worldDown)
        let truth = simd_act(simd_quatd(angle: roll, axis: Vec3(0, 0, 1)).inverse, worldDown)
        return acos(min(1, max(-1, simd_dot(fused, truth)))) / degree
    }

    @Test("a gyroscope bias in tilt is learned instead of leaving a standing tilt")
    func biasIsLearned() throws {
        // 0.3°/s about z (a tilt axis): the proportional term alone holds ≈ 1° off.
        let bias = Vec3(0, 0, 0.3 * Self.degree)
        let readings = Self.readings(seconds: 120, bias: bias, roll: { _ in 0 }, rollRate: { _ in 0 })
        let track = try #require(AttitudeFusion.track(count: readings.count, outputRate: 30) { readings[$0] })
        let last = try #require(track.samples.last)
        let error = Self.tiltError(track, sample: last, roll: 0)
        #expect(error < 0.1, "tilt after two minutes \(error)°")
    }

    @Test("a camera rocking as recording starts still begins level")
    func movingStart() throws {
        // ±20° at 1 Hz for the first 1.5 s, then still: the first half second
        // is all one way, so its raw mean is ≈ 13° off.
        let roll: (Double) -> Double = { t in t < 1.5 ? 20 * Self.degree * sin(2 * .pi * t) : 0 }
        let rollRate: (Double) -> Double = { t in t < 1.5 ? 20 * Self.degree * 2 * .pi * cos(2 * .pi * t) : 0 }
        let readings = Self.readings(seconds: 6, roll: roll, rollRate: rollRate)
        let track = try #require(AttitudeFusion.track(count: readings.count, outputRate: 30) { readings[$0] })
        for sample in track.samples where sample.time <= 1.5 {
            let error = Self.tiltError(track, sample: sample, roll: roll(sample.time))
            #expect(error < 1, "tilt at \(sample.time) s: \(error)°")
        }
    }

    @Test("a jolt in the gravity window is left out of the world's gravity")
    func joltIsLeftOut() throws {
        var readings = Self.readings(seconds: 3, roll: { _ in 0 }, rollRate: { _ in 0 })
        // A sideways knock of 2 g for 50 ms, a quarter second in.
        for index in 50..<60 { readings[index].accelerometer += Vec3(19.62, 0, 0) }
        let track = try #require(AttitudeFusion.track(count: readings.count, outputRate: 30) { readings[$0] })
        let first = try #require(track.samples.first)
        #expect(Self.tiltError(track, sample: first, roll: 0) < 0.01)
    }
}
