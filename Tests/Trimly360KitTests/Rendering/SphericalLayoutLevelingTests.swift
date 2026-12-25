//
//  SphericalLayoutLevelingTests.swift
//  Trimly360KitTests
//
//  The levelling every camera gets when nothing is asked for, as the stitch draws
//  it: a GoPro by the gravity of each frame, an Osmo 360 once by its first
//  frame's attitude. What the files say is read and tested in
//  `GoProLevelingTests` and `DJIStartLevelingTests`.
//

import TrimlyMediaKitTestSupport
@_spi(Trimly360Kit) import TrimlyMediaKit
import Foundation
import simd
import Testing
@testable import Trimly360Kit

@Suite("Spherical layout levelling in the stitch")
struct SphericalLayoutLevelingTests {
    // MARK: - GoPro

    private let tracks = [
        SphericalVideoTrack(id: 1, width: 4096, height: 1344),
        SphericalVideoTrack(id: 6, width: 4096, height: 1344),
    ]

    @Test("a tilted recording pans about gravity, keeping elevation at every yaw",
          arguments: [false, true])
    func tiltedRecordingKeepsYawLevel(wideOffsets: Bool) throws {
        let layout = try #require(try SphericalProbeRequest(pathExtension: "360", videoTracks: tracks)
            .inspect(reading: MediaDataSource(GoProStub.fileWithGravity(wideOffsets: wideOffsets))).layout)
        let parameters = SphericalKernelParameters(layout: layout)
        let down = Vec3(0, -0.6, 0.8)
        for pitch in [-35.0, 0, 25] {
            for yaw in stride(from: -180.0, through: 180, by: 30) {
                let rotation = try #require(parameters.rotations(for: .viewport(SphericalView(yawDegrees: yaw, pitchDegrees: pitch))).first)
                let forward = rotation.apply(Vec3(0, 0, 1))
                #expect(Approx.equal((forward * down).sum(), -sin(pitch * SphericalMath.degree), tolerance: 1e-9))
            }
        }
    }

    @Test("the default levelling follows the read gravity on the source clock, including after a seek")
    func followsChangingTilt() throws {
        let bytes = GoProStub.fileWithGravity()
        let layout = try #require(try SphericalProbeRequest(pathExtension: "360", videoTracks: tracks)
            .inspect(reading: MediaDataSource(bytes)).layout)
        let parameters = SphericalKernelParameters(layout: layout)
        let data = try #require(try SphericalMotionReader.read(MediaDataSource(bytes), layout: layout))
        let motion = try #require(SphericalMotionCorrection.resolve(.default, layout: layout, data: data))
        #expect(motion.mode == .gravity)
        // Deliberately visit times out of order: a backward seek cannot keep
        // the gravity of the later frame. The middle is halfway between packets.
        for (time, rawDown) in [(1.5, Vec3(0.6, -0.8, 0)), (0.75, Vec3(0.3, -0.7, 0.4)), (0.0, Vec3(0, -0.6, 0.8))] {
            let down = try #require(SphericalMath.normalized(rawDown))
            for yaw in [-135.0, -45, 0, 60, 170] {
                let view = SphericalOutputProjection.viewport(SphericalView(yawDegrees: yaw, pitchDegrees: 25))
                let rotation = try #require(parameters.rotations(for: view, at: time, motion: motion).first)
                #expect(Approx.equal((rotation.apply(Vec3(0, 0, 1)) * down).sum(), -sin(25 * SphericalMath.degree), tolerance: 1e-9))
            }
            let sphere = try #require(parameters.rotations(for: .equirectangular, at: time, motion: motion).first)
            #expect(Approx.equal(sphere.apply(Vec3(0, 1, 0)), down, tolerance: 1e-9))
        }
        // Without the telemetry every frame is levelled by the start gravity,
        // which is exactly the read timeline's first frame.
        let start = SphericalMath.normalized(Vec3(0, -0.6, 0.8))!
        for time in [0.0, 1.5] {
            let sphere = try #require(parameters.rotations(for: .equirectangular, at: time).first)
            #expect(Approx.equal(sphere.apply(Vec3(0, 1, 0)), start, tolerance: 1e-9))
        }
        #expect(parameters.rotations(for: .equirectangular, at: 0) == parameters.rotations(for: .equirectangular, at: 0, motion: motion))
    }

    @Test("a GoPro whose start gravity was read levels by default")
    func goProLevelsByDefault() throws {
        let layout = try #require(try SphericalProbeRequest(pathExtension: "360", videoTracks: tracks)
            .inspect(reading: MediaDataSource(GoProStub.fileWithGravity(packetCount: 300))).layout)
        #expect(SphericalStabilization.levelsByDefault(layout))
    }

    // MARK: - Osmo 360

    /// The attitude of a camera turned `degrees` about its IMU y axis (left).
    private static func pitched(_ degrees: Double) -> simd_quatd {
        simd_quatd(angle: degrees * .pi / 180, axis: SIMD3(0, 1, 0))
    }

    private static func osmo(_ data: Data) throws -> LensCalibration {
        let layout = try SphericalProbeRequest(pathExtension: "osv", videoTracks: [.init(id: 1, width: 3840, height: 3840), .init(id: 2, width: 3840, height: 3840)])
            .inspect(reading: MediaDataSource(data)).layout
        guard case let .dualFisheye(_, calibration)? = layout else { throw LayoutError.notDualFisheye }
        return calibration
    }

    private enum LayoutError: Error { case notDualFisheye }

    @Test("levelling moves the layout's mount, not the lenses' own: the motion correction's frame is unchanged")
    func lensFromCameraUnchanged() throws {
        let tilted = try Self.osmo(DJIOSVStub.recording([Self.pitched(30)]))
        var plain = tilted
        plain.gravity = .none
        plain.downBody = Leveling.uprightDown
        func layout(_ calibration: LensCalibration) -> SphericalLayout {
            .dualFisheye(.twoTracks(lens0: 1, lens1: 2), calibration)
        }
        let levelled = SphericalKernelParameters(layout: layout(tilted))
        let before = SphericalKernelParameters(layout: layout(plain))
        #expect(levelled.motionMount != before.motionMount)
        for (a, b) in zip(levelled.lensFromCamera, before.lensFromCamera) {
            #expect(Approx.equal(a, b, tolerance: 1e-9))
        }
        // And what the renderer draws with no motion data is mount · lensFromCamera.
        for (rotation, lens) in zip(levelled.layoutRotations, levelled.lensFromCamera) {
            #expect(Approx.equal(rotation, lens * levelled.motionMount, tolerance: 1e-9))
        }
    }

    @Test("it is a layout default, not a setting: nothing is read for it and stabilization stays off")
    func notASetting() throws {
        let layout = SphericalLayout.dualFisheye(.twoTracks(lens0: 1, lens1: 2), try Self.osmo(DJIOSVStub.recording([Self.pitched(30)])))
        #expect(!SphericalStabilization.levelsByDefault(layout))
        #expect(SphericalStabilization.default.isLayoutDefault(for: layout))
        #expect(!SphericalStabilization.default.needsMotionData(for: layout))
        #expect(SphericalMotionCorrection.resolve(.default, layout: layout, data: nil) == nil)
    }
}
