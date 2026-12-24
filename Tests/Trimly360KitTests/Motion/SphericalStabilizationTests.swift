//
//  SphericalStabilizationTests.swift
//  Trimly360KitTests
//
//  Gyro stabilization and horizon lock of a 360° file: which settings read the
//  telemetry, and the rotation the stitch puts between the layout's mount and
//  the user's view. The attitude track and what it gives are tested in
//  `SphericalMotionTrackTests` and `SphericalMotionDataTests`.
//

import Foundation
import simd
import Testing
@testable import Trimly360Kit

@Suite("Spherical stabilization")
struct SphericalStabilizationTests {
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

    private static let insta360: SphericalLayout = {
        var calibration = Insta360Calibration.nominalX3(frameSquare: 2880)
        calibration.gravity = .imu
        calibration.downBody = SphericalMath.normalized(Vec3(1, 0.1, -0.05))!
        return .dualFisheye(.twoTracks(lens0: 2, lens1: 1), calibration)
    }()

    private static func goPro(gravity: Bool) -> SphericalLayout {
        var geometry = GoProEACGeometry(trackWidth: 4096, trackHeight: 1344)
        if gravity {
            geometry.startDown = Vec3(0, -1, 0)
        }
        return .goProEAC(geometry, faceTracks: FaceTrackPair(first: 1, second: 6))
    }

    // MARK: - Settings

    @Test("the default reads no telemetry but a GoPro's gravity; a GoPro locks its horizon by default")
    func defaults() {
        let settings = SphericalStabilization()
        #expect(!settings.needsMotionData(for: Self.insta360))
        #expect(!settings.resolvedHorizonLock(for: Self.insta360))
        #expect(settings.resolvedHorizonLock(for: Self.goPro(gravity: true)))
        #expect(!settings.resolvedHorizonLock(for: Self.goPro(gravity: false)))
        #expect(settings.isLayoutDefault(for: Self.goPro(gravity: true)))
        // Its per-frame levelling is the gravity timeline read with the attitude.
        #expect(settings.needsMotionData(for: Self.goPro(gravity: true)))
        #expect(!settings.needsMotionData(for: Self.goPro(gravity: false)))
        #expect(SphericalStabilization(horizonLock: false).needsMotionData(for: Self.goPro(gravity: true)))
        #expect(SphericalStabilization(horizonLock: true).needsMotionData(for: Self.insta360))
        #expect(SphericalStabilization(stabilize: true).needsMotionData(for: Self.goPro(gravity: true)))
    }

    @Test("the record carries only what moved off the default")
    func coding() throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        #expect(String(decoding: try encoder.encode(SphericalStabilization()), as: UTF8.self) == "{}")
        let value = SphericalStabilization(stabilize: true, horizonLock: false)
        #expect(try JSONDecoder().decode(SphericalStabilization.self, from: encoder.encode(value)) == value)
        #expect(try JSONDecoder().decode(SphericalStabilization.self, from: Data("{\"future\":1}".utf8)) == SphericalStabilization())
    }

    @Test("resolving: the layout default is nil, a missing attitude falls back, a GoPro can drop its gravity lock")
    func resolve() {
        let data = SphericalMotionData(track: Self.track { _ in Self.about(Vec3(0, 1, 0), 0) })
        let insta = Self.insta360
        #expect(SphericalMotionCorrection.resolve(.init(), layout: insta, data: data) == nil)
        #expect(SphericalMotionCorrection.resolve(.init(stabilize: true), layout: insta, data: nil) == nil)
        #expect(SphericalMotionCorrection.resolve(.init(stabilize: true), layout: insta, data: data)?.mode
            == .tracked(stabilize: true, horizonLock: false))
        #expect(SphericalMotionCorrection.resolve(.init(horizonLock: true), layout: insta, data: data)?.mode
            == .tracked(stabilize: false, horizonLock: true))
        let goPro = Self.goPro(gravity: true)
        #expect(SphericalMotionCorrection.resolve(.init(), layout: goPro, data: data) == nil)
        #expect(SphericalMotionCorrection.resolve(.init(horizonLock: false), layout: goPro, data: nil)?.mode == .fixed)
        #expect(SphericalMotionCorrection.resolve(.init(horizonLock: false), layout: goPro, data: data)?.mode == .fixed)
        #expect(SphericalMotionCorrection.resolve(.init(stabilize: true), layout: goPro, data: nil) == nil)
        #expect(SphericalMotionCorrection.resolve(.init(stabilize: true), layout: goPro, data: data)?.mode
            == .tracked(stabilize: true, horizonLock: true))
        #expect(SphericalMotionCorrection.resolve(.init(stabilize: true), layout: .equirectangular(.full), data: nil) == nil)
        // A GoPro's read gravity is its default levelling — also what an
        // attitude asked for but missing falls back to — but not a lock turned off.
        let gravity = GoProGravityTimeline(samples: [.init(time: 0, down: Vec3(0, -1, 0)), .init(time: 1, down: Vec3(0.1, -1, 0))])
        let gravityOnly = SphericalMotionData(track: nil, gravity: gravity)
        let both = SphericalMotionData(track: data.track, gravity: gravity)
        #expect(SphericalMotionCorrection.resolve(.init(), layout: goPro, data: gravityOnly)?.mode == .gravity)
        #expect(SphericalMotionCorrection.resolve(.init(horizonLock: true), layout: goPro, data: both)?.mode == .gravity)
        #expect(SphericalMotionCorrection.resolve(.init(stabilize: true), layout: goPro, data: gravityOnly)?.mode == .gravity)
        #expect(SphericalMotionCorrection.resolve(.init(stabilize: true), layout: goPro, data: both)?.mode
            == .tracked(stabilize: true, horizonLock: true))
        #expect(SphericalMotionCorrection.resolve(.init(horizonLock: false), layout: goPro, data: gravityOnly)?.mode == .fixed)
        // A GoPro without GRAV, and every other camera, ignore gravity.
        #expect(SphericalMotionCorrection.resolve(.init(), layout: Self.goPro(gravity: false), data: gravityOnly) == nil)
        #expect(SphericalMotionCorrection.resolve(.init(), layout: insta, data: gravityOnly) == nil)
    }

    // MARK: - The rotation

    @Test("a fixed correction keeps the mount")
    func fixedKeepsTheMount() throws {
        for layout in try Self.layouts() {
            let geometry = layout.geometry
            #expect(SphericalMotionCorrection(mode: .fixed).cameraFromView(at: 1, geometry: geometry) == geometry.motionMount)
        }
    }

    // MARK: - The stitch

    private static func layouts() throws -> [SphericalLayout] {
        let dji = DJICamdBox.nominalOsmo360()
        return [insta360, goPro(gravity: true), .dualFisheye(.twoTracks(lens0: 1, lens1: 2), dji), .equirectangular(.full)]
    }

    @Test("every layout's rotations are its lenses' rotations from the camera times its mount")
    func mountFactorsTheLayout() throws {
        for layout in try Self.layouts() {
            let parameters = SphericalKernelParameters(layout: layout)
            for (lens, whole) in zip(parameters.lensFromCamera, parameters.layoutRotations) {
                #expect(Approx.equal(lens * parameters.motionMount, whole, tolerance: 1e-12))
            }
            #expect(parameters.motionMount.determinant > 0)
        }
    }

    @Test("a fixed correction renders the static layout; a GoPro then stops following its gravity")
    func fixedCorrectionInTheStitch() throws {
        let view = SphericalView(yawDegrees: 40, pitchDegrees: 10, fovDegrees: 80)
        for layout in try Self.layouts() {
            let parameters = SphericalKernelParameters(layout: layout)
            let fixed = parameters.rotations(for: .viewport(view), at: 3, motion: SphericalMotionCorrection(mode: .fixed))
            let expected = parameters.layoutRotations.map { $0 * view.normalized.rotation }
            #expect(zip(fixed, expected).allSatisfy { Approx.equal($0, $1, tolerance: 1e-12) })
        }
    }

    @Test("a stabilized camera that holds still renders exactly the static layout")
    func stillCameraInTheStitch() throws {
        let still = SphericalMotionData(track: Self.track { _ in Self.about(Vec3(0.3, 1, 0.2), 70) })
        let motion = SphericalMotionCorrection(mode: .tracked(stabilize: true, horizonLock: false), data: still)
        for layout in try Self.layouts() {
            let parameters = SphericalKernelParameters(layout: layout)
            let tracked = parameters.rotations(for: .equirectangular, at: 1.5, motion: motion)
            #expect(zip(tracked, parameters.layoutRotations).allSatisfy { Approx.equal($0, $1, tolerance: 1e-9) })
        }
    }
}
