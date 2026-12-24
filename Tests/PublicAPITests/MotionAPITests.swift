//
//  MotionAPITests.swift
//  PublicAPITests
//
//  Telemetry a caller has stored and rebuilt, and the rotation it gives a frame.
//

import Foundation
import simd
import Testing
import Trimly360Kit

struct MotionAPITests {
    private func goProLayout() throws -> SphericalLayout {
        let tracks = [SphericalProbe.VideoTrack(id: 1, width: 4096, height: 1344), .init(id: 6, width: 4096, height: 1344)]
        return try #require(try SphericalProbeRequest(pathExtension: "360", videoTracks: tracks).inspect(reading: SphericalDataSource(Data())).layout)
    }

    /// A camera that rolls 10° about its lens axis in a second, with the world's
    /// down along its y axis at the start.
    private func track(isTruncated: Bool) throws -> SphericalMotionTrack {
        let samples = (0...10).map { step in
            SphericalMotionTrack.Sample(
                time: Double(step) / 10, attitude: simd_quatd(angle: Double(step) * .pi / 180, axis: Vec3(0, 0, 1))
            )
        }
        return try #require(SphericalMotionTrack(cleanSamples: samples, worldDown: Vec3(0, 1, 0), isTruncated: isTruncated))
    }

    @Test func theAttitudeAtATime() throws {
        let whole = try track(isTruncated: false)
        #expect(whole.startTime == 0 && whole.endTime == 1 && whole.samples.count == 11 && !whole.isTruncated)
        #expect(whole.worldDown == Vec3(0, 1, 0))
        let middle = try #require(whole.attitudeIfCovered(at: 0.55))
        #expect(abs(middle.angle - 5.5 * .pi / 180) < 1e-9)
        #expect(whole.attitudeIfCovered(at: 2) == whole.samples.last?.attitude)
        #expect(whole.attitudeIfCovered(at: .nan) == nil)
        #expect(try track(isTruncated: true).attitudeIfCovered(at: 2) == nil)
        #expect(SphericalMotionTrack(cleanSamples: [], worldDown: Vec3(0, 1, 0), isTruncated: false) == nil)
    }

    @Test func aFrameHeldLevel() throws {
        let layout = try goProLayout()
        #expect(SphericalMotionReader.mayHaveMotion(layout))
        #expect(!SphericalMotionReader.mayHaveMotion(.equirectangular(.full)))
        #expect(try SphericalMotionReader.read(SphericalDataSource(Data()), layout: layout) == nil)

        let geometry = layout.geometry
        let motion = SphericalMotionData(track: try track(isTruncated: true))
        #expect(motion.hasAttitude && motion.gravity == nil && motion.attitudeEndsAt == 1)
        #expect(motion == SphericalMotionData(track: try track(isTruncated: true)))
        #expect(motion != SphericalMotionData(track: try track(isTruncated: false)))
        let level = try #require(motion.cameraFromView(at: 1, geometry: geometry, stabilized: false, horizonLocked: true))
        // The camera has rolled 10° one way, so the picture's down is 10° the other way in it.
        let down = level.apply(Vec3(0, 1, 0))
        #expect(abs(down.x - sin(10 * .pi / 180)) < 1e-9 && abs(down.y - cos(10 * .pi / 180)) < 1e-9)
        let fixed = try #require(motion.cameraFromView(at: 1, geometry: geometry, stabilized: false, horizonLocked: false))
        #expect(abs(fixed.apply(Vec3(0, 1, 0)).y - 1) < 1e-9)
        #expect(motion.cameraFromView(at: 1.5, geometry: geometry, stabilized: true, horizonLocked: true) == nil)
        // What a renderer turns input 0 by.
        let input = geometry.viewToInputs[0] * geometry.motionMount.transposed * level
        #expect(abs(input.apply(Vec3(0, 1, 0)).y + cos(10 * .pi / 180)) < 1e-9)
    }

    @Test func gravityAloneLevelsButDoesNotStabilize() throws {
        let samples = [GoProGravityTimeline.Sample(time: 0, down: Vec3(0, -1, 0)), .init(time: 1, down: Vec3(1, 0, 0))]
        let gravity = try #require(GoProGravityTimeline(cleanSamples: samples, isTruncated: true))
        #expect(gravity.samples.map(\.time) == [0, 1] && gravity.samples[1].down == Vec3(1, 0, 0))
        #expect(gravity.isTruncated && gravity.coverageEnd == 1)
        #expect(try #require(gravity.viewToCamera(at: 1)).apply(Vec3(0, 1, 0)) == Vec3(1, 0, 0))
        #expect(gravity.viewToCamera(at: 1.5) == nil)
        let motion = SphericalMotionData(track: nil, gravity: gravity)
        #expect(!motion.hasAttitude && motion.track == nil && motion.gravity == gravity && motion.attitudeEndsAt == nil)
        #expect(motion.cameraFromView(at: 0, geometry: try goProLayout().geometry, stabilized: true, horizonLocked: true) == nil)
    }

    @Test func aFailedReadIsNotMissingTelemetry() {
        let error = SphericalMotionReadError.sampleTableTooLarge(size: 1 << 30)
        #expect(error != .truncatedMoov)
        #expect(error.localizedDescription.contains("1073741824"))
        // A movie box that says it is longer than the file.
        let cut = SyntheticMP4.uint32(4096) + Data("moov".utf8) + Data(count: 64)
        #expect(throws: SphericalMotionReadError.truncatedMoov) {
            _ = try SphericalMotionReader.read(SphericalDataSource(cut), layout: try goProLayout())
        }
    }
}
