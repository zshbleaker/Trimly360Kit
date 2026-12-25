//
//  SphericalMotionCoverageTests.swift
//  Trimly360KitTests
//
//  Telemetry that stops before the recording does: past its end the stitch is
//  left to the layout's own levelling instead of freezing on the last attitude it
//  knew, and a render spec says which ranges it does not reach. That the readers
//  cut it there is tested with them.
//

import TrimlyMediaKitTestSupport
@_spi(Trimly360Kit) import TrimlyMediaKit
import Foundation
import simd
import Testing
@testable import Trimly360Kit

@Suite("Spherical motion coverage")
struct SphericalMotionCoverageTests {
    private static let degree = Double.pi / 180

    private static func angle(_ a: Mat3, _ b: Mat3) -> Double {
        let r = a.transposed * b
        return acos(min(1, max(-1, (r.m00 + r.m11 + r.m22 - 1) / 2))) / degree
    }

    @Test("past the end of a truncated track the correction is the layout's mount, not the last attitude")
    func correctionPastTheTrackEnd() {
        // A camera that rocks 10° about z once a second: the stabilized view
        // undoes the rock, so inside the track the correction is far from the mount.
        let samples = stride(from: 0.0, through: 2.25, by: 0.01).map {
            SphericalMotionTrack.Sample(
                time: $0, attitude: simd_quatd(angle: 10 * Self.degree * sin(2 * .pi * $0), axis: Vec3(0, 0, 1))
            )
        }
        let layout = SphericalLayout.dualFisheye(.twoTracks(lens0: 2, lens1: 1), Insta360Calibration.nominalX3(frameSquare: 2880))
        let geometry = layout.geometry
        let mount = geometry.motionMount
        let correction = { (truncated: Bool) -> SphericalMotionCorrection in
            let track = SphericalMotionTrack(samples: samples, worldDown: Vec3(0, 1, 0), isTruncated: truncated)!
            return SphericalMotionCorrection(
                mode: .tracked(stabilize: true, horizonLock: false), data: SphericalMotionData(track: track)
            )
        }
        let cut = correction(true)
        #expect(Self.angle(cut.cameraFromView(at: 1.25, geometry: geometry), mount) > 1, "inside the track the rock is undone")
        #expect(Self.angle(cut.cameraFromView(at: 3.0, geometry: geometry), mount) < 1e-9, "past it: the mount, nothing frozen")
        // A complete track holds its last attitude.
        let complete = correction(false)
        let held = complete.cameraFromView(at: 3.0, geometry: geometry)
        #expect(Self.angle(held, mount) > 1)
        #expect(Self.angle(held, complete.cameraFromView(at: 2.25, geometry: geometry)) < 1e-9)
    }

    @Test("GoPro correction and a render spec's coverage stop where its telemetry was cut")
    func goProTelemetryBudget() throws {
        let geometry = GoProEACGeometry(trackWidth: 4096, trackHeight: 1344, startDown: Vec3(0, -1, 0))
        let layout = SphericalLayout.goProEAC(geometry, faceTracks: FaceTrackPair(first: 1, second: 6))
        // The whole recording, and the same read stopped after its first packet, four frames in.
        let complete = try #require(try SphericalMotionReader.read(MediaDataSource(GoProStub.turningFile()), layout: layout))
        let track = try #require(complete.track)
        let gravity = try #require(complete.gravity)
        let data = SphericalMotionData(
            track: SphericalMotionTrack(cleanSamples: Array(track.samples.prefix(4)), worldDown: track.worldDown, isTruncated: true),
            gravity: GoProGravityTimeline(cleanSamples: Array(gravity.samples.prefix(4)), isTruncated: true)
        )
        #expect(data.attitudeEndsAt == 0.75)
        var spec = SphericalRenderSpec(layout: layout, defaultView: SphericalView(), exportMode: .default)
        let kernel = SphericalKernelParameters(layout: layout)
        let projection = SphericalOutputProjection.equirectangular

        for stabilize in [false, true] {
            spec.stabilization.stabilize = stabilize
            spec.motionData = data
            #expect(!spec.lacksMotionCorrection(over: [0...0.75]))
            #expect(spec.lacksMotionCorrection(over: [0.5...1.25]))
            #expect(spec.lacksMotionCorrection(over: [1.5...1.5]))
            let correctedHead = kernel.rotations(for: projection, at: 0.5, motion: spec.motion)
            let fixed = kernel.rotations(for: projection)
            #expect(correctedHead != fixed)
            let tail = kernel.rotations(for: projection, at: 1.5, motion: spec.motion)
            #expect(tail == fixed)
            spec.motionData = complete
            #expect(!spec.lacksMotionCorrection(over: [0.5...1.25, 1.5...1.5]))
            #expect(kernel.rotations(for: projection, at: 0.5, motion: spec.motion) !=
                    kernel.rotations(for: projection, at: 1.5, motion: spec.motion))
        }

        // A GRAV-only file still warns for its uncovered default levelling.
        spec.stabilization = .default
        spec.motionData = SphericalMotionData(track: nil, gravity: data.gravity)
        #expect(!spec.lacksMotionCorrection(over: [0...0.75]))
        #expect(spec.lacksMotionCorrection(over: [1.5...1.5]))
    }

    @Test("a spec reports the clips a truncated track does not reach; a complete one reports none")
    func specReportsUncoveredClips() throws {
        let samples = stride(from: 0.0, through: 10.0, by: 0.1).map {
            SphericalMotionTrack.Sample(time: $0, attitude: simd_quatd(angle: $0 * 0.1, axis: Vec3(0, 0, 1)))
        }
        func spec(truncated: Bool) -> SphericalRenderSpec {
            var calibration = Insta360Calibration.nominalX3(frameSquare: 2880)
            calibration.gravity = .imu
            var spec = SphericalRenderSpec(
                layout: .dualFisheye(.twoTracks(lens0: 2, lens1: 1), calibration),
                defaultView: SphericalView(), exportMode: .default
            )
            spec.stabilization.stabilize = true
            let track = SphericalMotionTrack(samples: samples, worldDown: Vec3(0, 1, 0), isTruncated: truncated)!
            spec.motionData = SphericalMotionData(track: track)
            return spec
        }
        let inside = 1.0...5.0, straddling = 8.0...12.0, beyond = 20.0...30.0
        #expect(!spec(truncated: true).lacksMotionCorrection(over: [inside]))
        #expect(spec(truncated: true).lacksMotionCorrection(over: [inside, straddling]))
        #expect(spec(truncated: true).lacksMotionCorrection(over: [beyond]))
        #expect(!spec(truncated: false).lacksMotionCorrection(over: [straddling, beyond]))
        #expect(!spec(truncated: true).lacksMotionCorrection(over: []))
    }
}
