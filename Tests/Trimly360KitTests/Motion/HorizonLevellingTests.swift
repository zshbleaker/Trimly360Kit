//
//  HorizonLevellingTests.swift
//  Trimly360KitTests
//
//  Horizon lock and a GoPro's gravity levelling through a pitch past
//  straight up: the levelled picture keeps facing the way
//  it was going instead of turning half a turn in one frame, while a camera
//  well off vertical still faces exactly where it faces.
//

import Foundation
import simd
import Testing
@testable import Trimly360Kit

@Suite("Spherical horizon levelling through vertical")
struct HorizonLevellingTests {
    private static let degree = Double.pi / 180

    private static func about(_ axis: Vec3, _ degrees: Double) -> simd_quatd {
        simd_quatd(angle: degrees * degree, axis: simd_normalize(axis))
    }

    private static func track(duration: Double = 4, rate: Double = 100, _ attitude: (Double) -> simd_quatd) -> SphericalMotionTrack {
        let samples = stride(from: 0.0, through: duration, by: 1 / rate).map {
            SphericalMotionTrack.Sample(time: $0, attitude: attitude($0))
        }
        return SphericalMotionTrack(samples: samples, worldDown: Vec3(0, 1, 0))!
    }

    /// Degrees between two directions.
    private static func angle(_ a: Vec3, _ b: Vec3) -> Double {
        acos(min(1, max(-1, (simd_normalize(a) * simd_normalize(b)).sum()))) / degree
    }

    /// Where the locked picture looks in the world at `t`, and its down.
    private static func lockedWorld(_ data: SphericalMotionData, stabilize: Bool = false, at t: Double, mount: Mat3 = .identity) -> Mat3 {
        let geometry = SphericalGeometry(viewToInputs: [mount], motionMount: mount, regions: [])
        return data.track!.rotation(at: t)
            * data.cameraFromView(at: t, geometry: geometry, stabilized: stabilize, horizonLocked: true)!
    }

    @Test("a camera pitched up past straight up, wobbling, keeps the locked picture facing ahead")
    func horizonLockPitchesThroughTheZenith() {
        // Up to 120° and back over four seconds, a 2° roll wobble on top.
        let data = SphericalMotionData(track: Self.track {
            Self.about(Vec3(1, 0, 0), 120 * sin(.pi * $0 / 4)) * Self.about(Vec3(0, 0, 1), 2 * sin(2 * .pi * 3 * $0))
        })
        var previous: Vec3?
        for t in stride(from: 0.0, through: 4.0, by: 0.005) {
            let world = Self.lockedWorld(data, at: t)
            #expect(Approx.equal(world.column(1), Vec3(0, 1, 0), tolerance: 1e-9), "level at t=\(t)")
            #expect(Approx.equal(world.determinant, 1, tolerance: 1e-9))
            let forward = world.column(2)
            // Facing ahead: a roll about the lens while it looks straight up is a turn, so a few degrees.
            #expect(Self.angle(forward, Vec3(0, 0, 1)) < 5, "t=\(t)")
            if let previous { #expect(Self.angle(previous, forward) < 1, "no jump at t=\(t)") }
            previous = forward
        }
    }

    @Test("the stabilized copy pitching past straight up keeps facing ahead too")
    func stabilizedLockPitchesThroughTheZenith() {
        let data = SphericalMotionData(track: Self.track(duration: 8) {
            Self.about(Vec3(1, 0, 0), 120 * sin(.pi * $0 / 8))
        })
        for t in stride(from: 0.0, through: 8.0, by: 0.01) {
            let world = Self.lockedWorld(data, stabilize: true, at: t)
            #expect(Approx.equal(world.column(1), Vec3(0, 1, 0), tolerance: 1e-9))
            #expect(Self.angle(world.column(2), Vec3(0, 0, 1)) < 1, "t=\(t)")
        }
    }

    @Test("a barrel roll a little nose-up keeps facing exactly where the camera faces")
    func barrelRollKeepsHeading() {
        let data = SphericalMotionData(track: Self.track {
            Self.about(Vec3(0, 1, 0), 40) * Self.about(Vec3(1, 0, 0), 5) * Self.about(Vec3(0, 0, 1), 360 * $0 / 4)
        })
        let ahead = Vec3(sin(40 * Self.degree), 0, cos(40 * Self.degree))
        for t in stride(from: 0.0, through: 4.0, by: 0.01) {
            let world = Self.lockedWorld(data, at: t)
            #expect(Approx.equal(world.column(2), ahead, tolerance: 1e-9), "t=\(t)")
        }
    }

    @Test("a mount looking along another camera axis is followed through vertical as well")
    func mountedAxisPitchesThroughTheZenith() {
        // The picture looks along the camera's −x (an Insta360-like body frame).
        let mount = Mat3.rotationY(-.pi / 2)
        let data = SphericalMotionData(track: Self.track {
            Self.about(Vec3(0, 0, 1), -110 * sin(.pi * $0 / 4))
        })
        let start = Self.lockedWorld(data, at: 0, mount: mount).column(2)
        for t in stride(from: 0.0, through: 4.0, by: 0.01) {
            let world = Self.lockedWorld(data, at: t, mount: mount)
            #expect(Approx.equal(world.column(1), Vec3(0, 1, 0), tolerance: 1e-9))
            #expect(Self.angle(world.column(2), start) < 1, "t=\(t)")
        }
    }

    // MARK: - GoPro gravity

    /// A GoPro pitching about its x axis: gravity in the face-table frame
    /// (y up) for a pitch of `degrees`.
    private static func goProDown(pitch degrees: Double) -> Vec3 {
        let a = degrees * degree
        return Vec3(0, -cos(a), sin(a))
    }

    @Test("a GoPro's gravity levelling follows a pitch past straight up without turning round")
    func goProGravityPitchesThroughTheZenith() throws {
        let samples = stride(from: 0.0, through: 4.0, by: 1.0 / 60).map {
            GoProGravityTimeline.Sample(time: $0, down: Self.goProDown(pitch: 120 * sin(.pi * $0 / 4)))
        }
        let timeline = GoProGravityTimeline(samples: samples)
        let first = try #require(timeline.viewToCamera(at: 0))
        #expect(first == GoProGravityTimeline.levelledFrame(down: samples[0].down), "the first frame levels as one pose does")
        var previous: Vec3?
        for t in stride(from: 0.0, through: 4.0, by: 0.005) {
            let frame = try #require(timeline.viewToCamera(at: t))
            let down = try #require(timeline.down(at: t))
            #expect(Approx.equal(frame.column(1), down, tolerance: 1e-9))
            #expect(Approx.equal(frame.determinant, -1, tolerance: 1e-9), "EAC's y is up")
            if let previous { #expect(Self.angle(previous, frame.column(2)) < 1, "no jump at t=\(t)") }
            previous = frame.column(2)
        }
    }

    @Test("a GoPro well off vertical levels exactly as one pose does")
    func goProGravityOffVerticalIsThePoseRule() throws {
        let samples = stride(from: 0.0, through: 2.0, by: 1.0 / 60).map {
            GoProGravityTimeline.Sample(time: $0, down: SphericalMath.normalized(Vec3(0.3 * sin($0), -1, 0.4 * cos(3 * $0)))!)
        }
        let timeline = GoProGravityTimeline(samples: samples)
        for sample in samples {
            let frame = try #require(timeline.viewToCamera(at: sample.time))
            let pose = try #require(GoProGravityTimeline.levelledFrame(down: sample.down))
            #expect(Approx.equal(frame.column(2), pose.column(2), tolerance: 1e-9))
        }
    }

    // MARK: - The table

    @Test("carrying a heading by the smallest turn keeps it level and keeps a turn about gravity")
    func carryingIsTheSmallestTurn() {
        let heading = HorizonHeadings.carried(Vec3(0, 0, 1), from: Vec3(0, 1, 0), to: SphericalMath.normalized(Vec3(0, 1, 0.2))!)
        #expect(Approx.equal((heading * SphericalMath.normalized(Vec3(0, 1, 0.2))!).sum(), 0, tolerance: 1e-12))
        #expect(heading.x == 0 && heading.z > 0)
        #expect(HorizonHeadings.pull(offVertical: 0.1, seconds: 1) == 0)
        #expect(HorizonHeadings.pull(offVertical: 0.6, seconds: 0) == 1)
        let between = HorizonHeadings.pull(offVertical: 0.3, seconds: 0.01)
        #expect(between > 0 && between < 1)
    }
}
