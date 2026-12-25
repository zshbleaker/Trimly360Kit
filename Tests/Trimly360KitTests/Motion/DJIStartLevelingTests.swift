//
//  DJIStartLevelingTests.swift
//  Trimly360KitTests
//
//  An Osmo 360 is levelled once, by the attitude of its first frame, as an
//  Insta360 is by its IMU's mean gravity and a GoPro by its first GRAV. The
//  probe reads it, one djmd sample, into the layout's `downBody`; an upright
//  camera is a no-op.
//

@_spi(Trimly360Kit) import TrimlyMediaKit
import Foundation
import simd
import Testing
@testable import Trimly360Kit

@Suite("Osmo 360 start levelling")
struct DJIStartLevelingTests {
    private static let degree = Double.pi / 180
    private static let tracks = [
        SphericalProbe.VideoTrack(id: 1, width: 3840, height: 3840),
        SphericalProbe.VideoTrack(id: 2, width: 3840, height: 3840),
    ]

    // MARK: - Fixtures

    /// The attitude of a camera turned `degrees` about its IMU y axis (left).
    private static func pitched(_ degrees: Double) -> simd_quatd {
        simd_quatd(angle: degrees * Self.degree, axis: SIMD3(0, 1, 0))
    }

    private static func calibration(_ layout: SphericalLayout?) throws -> LensCalibration {
        guard case let .dualFisheye(_, calibration)? = layout else { throw LayoutError.notDualFisheye }
        return calibration
    }

    private enum LayoutError: Error { case notDualFisheye }

    private static func probe(_ data: Data) throws -> LensCalibration {
        try calibration(SphericalProbeRequest(pathExtension: "osv", videoTracks: tracks).inspect(reading: MediaDataSource(data)).layout)
    }

    // MARK: - The reader

    @Test("the first frame's attitude gives gravity in the IMU frame, the header sample skipped")
    func startDown() throws {
        #expect(Approx.equal(try #require(try DJIMotionReader.startDown(MediaDataSource(DJIOSVStub.recording([simd_quatd(ix: 0, iy: 0, iz: 0, r: 1)])))),
                             Vec3(0, 0, -1), tolerance: 1e-6))
        // A camera pitched 30° about y: world down seen from the body is (sin θ, 0, −cos θ).
        let tilted = try #require(try DJIMotionReader.startDown(MediaDataSource(DJIOSVStub.recording([Self.pitched(30), Self.pitched(60)]))))
        #expect(Approx.equal(tilted, Vec3(sin(30 * Self.degree), 0, -cos(30 * Self.degree)), tolerance: 1e-6))
    }

    @Test("a frame without an attitude is passed over; no attitude, no djmd track and no file are no gravity")
    func startDownMissing() throws {
        let second = try #require(try DJIMotionReader.startDown(MediaDataSource(DJIOSVStub.recording([nil, Self.pitched(30)]))))
        #expect(Approx.equal(second, Vec3(0.5, 0, -cos(30 * Self.degree)), tolerance: 1e-6))
        #expect(try DJIMotionReader.startDown(MediaDataSource(DJIOSVStub.recording([nil, nil]))) == nil)
        #expect(try DJIMotionReader.startDown(MediaDataSource(DJIOSVStub.osvFile())) == nil)
        #expect(try DJIMotionReader.startDown(MediaDataSource(Data(MP4Fixture.zeros(256)))) == nil)
    }

    @Test("one sample is read of a long recording, not its telemetry")
    func startDownIsCheap() throws {
        let long = RecordingByteSource(DJIOSVStub.recording(Array(repeating: Optional(Self.pitched(10)), count: 5001)))
        _ = try DJIMotionReader.startDown(long)
        // Past the probe's own 64 KiB top-level request, a few small reads.
        #expect(long.bytesRead - 64 * 1024 < 24 * 1024, "read \(long.bytesRead) bytes")
    }

    // MARK: - The layout

    @Test("the probe levels an Osmo 360 by its first frame; without telemetry it stays as it was")
    func probeLevels() throws {
        let tilted = try Self.probe(DJIOSVStub.recording([Self.pitched(30)]))
        #expect(tilted.gravity == .imu)
        #expect(Approx.equal(tilted.downBody, Vec3(0.5, 0, -cos(30 * Self.degree)), tolerance: 1e-6))
        let none = try Self.probe(DJIOSVStub.osvFile())
        #expect(none.gravity == .none)
        #expect(LensProjection.djiMount(none) == LensProjection.djiViewToWorld)
    }

    @Test("an upright camera is levelled to exactly what it showed before")
    func uprightIsNoOp() throws {
        let upright = try Self.probe(DJIOSVStub.recording([simd_quatd(ix: 0, iy: 0, iz: 0, r: 1)]))
        var plain = upright
        plain.gravity = .none
        plain.downBody = Leveling.uprightDown
        #expect(upright.gravity == .imu)
        for (levelled, before) in zip(LensProjection.viewToLens(upright), LensProjection.viewToLens(plain)) {
            #expect(Approx.equal(levelled, before, tolerance: 1e-9))
        }
        #expect(Approx.equal(LensProjection.djiMount(upright), LensProjection.djiViewToWorld, tolerance: 1e-9))
    }

    @Test("a tilted camera's view is levelled: its down is gravity, its forward is on the horizon")
    func tiltedIsLevelled() throws {
        let calibration = try Self.probe(DJIOSVStub.recording([Self.pitched(30)]))
        let mount = LensProjection.djiMount(calibration)
        let down = calibration.downBody
        #expect(Approx.equal(mount.apply(Vec3(0, 1, 0)), down, tolerance: 1e-9))
        #expect(abs((mount.apply(Vec3(0, 0, 1)) * down).sum()) < 1e-9)
        // The unlevelled view of a pitched camera is not on the horizon.
        #expect(abs((LensProjection.djiViewToWorld.apply(Vec3(0, 0, 1)) * down).sum()) > 0.4)
    }

    @Test("levelling moves the layout's mount, not the lenses' own: the frame an attitude is applied in is unchanged")
    func lensFromCameraUnchanged() throws {
        let tilted = try Self.probe(DJIOSVStub.recording([Self.pitched(30)]))
        var plain = tilted
        plain.gravity = .none
        plain.downBody = Leveling.uprightDown
        func layout(_ calibration: LensCalibration) -> SphericalLayout {
            .dualFisheye(.twoTracks(lens0: 1, lens1: 2), calibration)
        }
        let levelled = layout(tilted).geometry
        let before = layout(plain).geometry
        #expect(levelled.motionMount != before.motionMount)
        for (a, b) in zip(levelled.viewToInputs, before.viewToInputs) {
            #expect(Approx.equal(
                a * levelled.motionMount.transposed, b * before.motionMount.transposed, tolerance: 1e-9
            ))
        }
    }
}
