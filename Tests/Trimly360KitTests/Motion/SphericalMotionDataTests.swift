//
//  SphericalMotionDataTests.swift
//  Trimly360KitTests
//
//  The rotation a recorded attitude gives a picture: stabilized, levelled,
//  and none where the attitude is not known. Through a pitch past vertical:
//  `HorizonLevellingTests`.
//

import Foundation
import simd
import Testing
@testable import Trimly360Kit

@Suite("Spherical motion data")
struct SphericalMotionDataTests {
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

    /// A geometry that mounts the picture by `mount`, whatever layout would.
    private static func mounted(_ mount: Mat3) -> SphericalGeometry {
        SphericalGeometry(viewToInputs: [mount], motionMount: mount, regions: [])
    }

    @Test("a camera that never turns keeps the mount")
    func stillCameraKeepsTheMount() throws {
        let geometry = Self.mounted(Mat3.rotationX(0.2) * Mat3.rotationY(-0.4))
        let tilted = SphericalMotionData(track: Self.track { _ in Self.about(Vec3(1, 0, 1), 25) })
        let stabilized = try #require(tilted.cameraFromView(at: 2, geometry: geometry, stabilized: true, horizonLocked: false))
        #expect(Self.angle(stabilized, geometry.motionMount) < 1e-6)
    }

    @Test("stabilize holds the picture where the smoothed camera looks while the camera shakes")
    func stabilizeRemovesShake() throws {
        let shaky = SphericalMotionData(track: Self.track(duration: 6) {
            Self.about(Vec3(1, 0, 0), 5 * sin(2 * .pi * 7 * $0)) * Self.about(Vec3(0, 0, 1), 4 * cos(2 * .pi * 9 * $0))
        })
        var worst = 0.0, worstRaw = 0.0
        for t in stride(from: 1.5, through: 4.5, by: 0.013) {
            let camera = shaky.track!.rotation(at: t)
            // Where the picture looks in the world: camera · cameraFromView.
            let world = camera * (try #require(shaky.cameraFromView(at: t, geometry: Self.mounted(.identity), stabilized: true, horizonLocked: false)))
            worst = max(worst, Self.angle(world, .identity))
            worstRaw = max(worstRaw, Self.angle(camera, .identity))
        }
        #expect(worstRaw > 5)
        #expect(worst < 0.5)
    }

    @Test("horizon lock levels a tilted, rolling camera and keeps its heading")
    func horizonLockLevels() throws {
        let down = Vec3(0, 1, 0)
        let rolling = SphericalMotionData(track: Self.track(worldDown: down) {
            // Heading 30°, pitched 15°, rolling about its own axis.
            Self.about(Vec3(0, 1, 0), 30) * Self.about(Vec3(1, 0, 0), 15) * Self.about(Vec3(0, 0, 1), 20 * sin($0))
        })
        for t in stride(from: 0.0, through: 4.0, by: 0.25) {
            let camera = rolling.track!.rotation(at: t)
            let world = camera * (try #require(rolling.cameraFromView(at: t, geometry: Self.mounted(.identity), stabilized: false, horizonLocked: true)))
            #expect(Approx.equal(world.column(1), down, tolerance: 1e-9), "t=\(t)")
            // Forward stays the camera's, laid level: 30° of heading.
            #expect(Approx.equal(world.column(2), Vec3(sin(30 * Self.degree), 0, cos(30 * Self.degree)), tolerance: 1e-9))
            #expect(Approx.equal(world.determinant, 1, tolerance: 1e-9))
        }
    }

    @Test("levelling keeps a mirrored frame mirrored, and looks ahead through the top when facing the ground")
    func levellingEdges() {
        let mirrored = Mat3([1, 0, 0, 0, -1, 0, 0, 0, 1]) * Mat3.rotationZ(0.3)
        let levelled = Leveling.levelled(mirrored, down: Vec3(0, 1, 0))
        #expect(levelled.determinant < 0)
        #expect(Approx.equal(levelled.column(1), Vec3(0, 1, 0), tolerance: 1e-12))
        // Looking straight down, the top of the picture (−y) is forward.
        let ground = Mat3(columns: Vec3(1, 0, 0), Vec3(0, 0, -1), Vec3(0, 1, 0))
        let ahead = Leveling.levelled(ground, down: Vec3(0, 1, 0))
        #expect(Approx.equal(ahead.column(2), Vec3(0, 0, 1), tolerance: 1e-12))
    }

    @Test("past the end of a truncated track there is no rotation, not the last attitude's")
    func pastTheTrackEnd() throws {
        // A camera that rocks 10° about z once a second: the stabilized view
        // undoes the rock, so inside the track the correction is far from the mount.
        let samples = stride(from: 0.0, through: 2.25, by: 0.01).map {
            SphericalMotionTrack.Sample(
                time: $0, attitude: simd_quatd(angle: 10 * Self.degree * sin(2 * .pi * $0), axis: Vec3(0, 0, 1))
            )
        }
        let mount = Mat3.rotationX(10 * Self.degree)
        let geometry = Self.mounted(mount)
        func rotation(at time: Double, truncated: Bool) -> Mat3? {
            let track = SphericalMotionTrack(samples: samples, worldDown: Vec3(0, 1, 0), isTruncated: truncated)!
            return SphericalMotionData(track: track).cameraFromView(at: time, geometry: geometry, stabilized: true, horizonLocked: false)
        }
        #expect(Self.angle(try #require(rotation(at: 1.25, truncated: true)), mount) > 1, "inside the track the rock is undone")
        #expect(rotation(at: 3.0, truncated: true) == nil, "past it: nothing known, nothing frozen")
        // A complete track holds its last attitude.
        let held = try #require(rotation(at: 3.0, truncated: false))
        #expect(Self.angle(held, mount) > 1)
        #expect(Self.angle(held, try #require(rotation(at: 2.25, truncated: false))) < 1e-9)
        // No attitude at all, nothing to follow.
        #expect(SphericalMotionData(track: nil).cameraFromView(at: 1, geometry: geometry, stabilized: true, horizonLocked: true) == nil)
    }
}
