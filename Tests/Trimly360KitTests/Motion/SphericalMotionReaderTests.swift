//
//  SphericalMotionReaderTests.swift
//  Trimly360KitTests
//
//  The three cameras' attitudes from synthetic files whose motion is known:
//  an Insta360 trailer's raw IMU (fused), a GoPro's CORI, an Osmo 360's
//  per-frame djmd attitude.
//

import TrimlyMediaKitTestSupport
@_spi(Trimly360Kit) import TrimlyMediaKit
import Foundation
import simd
import Testing
@testable import Trimly360Kit

@Suite("Spherical motion readers")
struct SphericalMotionReaderTests {
    private static let degree = Double.pi / 180

    private static func angle(_ a: Mat3, _ b: Mat3) -> Double {
        let r = a.transposed * b
        return acos(min(1, max(-1, (r.m00 + r.m11 + r.m22 - 1) / 2))) / degree
    }

    // MARK: - Insta360

    /// A two-second raw IMU at 1 kHz, its first sample 2.8 ms after the
    /// first frame: gravity along body x (an upright camera) and a steady
    /// turn about it, 1475 counts of a 2000 °/s range.
    private static func insta360File(withFrameTimes: Bool = true, firstFrameTime: Int? = nil) -> Data {
        var metadata = Insta360Stub.x5Metadata()
        if let firstFrameTime { metadata += Insta360Stub.pbVarintField(24, firstFrameTime) }
        metadata += Insta360Stub.pbVarintField(62, 1)
        metadata += Insta360Stub.pbBytesField(65, Insta360Stub.pbVarintField(1, 32) + Insta360Stub.pbVarintField(2, 2000))
        var imu: [UInt8] = []
        for index in 0..<2000 {
            imu += Insta360Stub.u64le(1_002_800 + 1000 * index)
            // Accelerometer: −1 g on IMU x (32 g full scale); gyroscope on IMU x.
            imu += Insta360Stub.u16le(32768 - 1024) + Insta360Stub.u16le(32768) + Insta360Stub.u16le(32768)
            imu += Insta360Stub.u16le(32768 + 1475) + Insta360Stub.u16le(32768) + Insta360Stub.u16le(32768)
        }
        var frames: [UInt8] = []
        for index in 0..<60 {
            frames += Insta360Stub.u64le(1_000_000 + 33_333 * index) + Insta360Stub.f64le(0.004)
        }
        let tail = Insta360Stub.indexedTail(
            metadata: metadata, imu: imu, padTo: 4096, extraRecords: withFrameTimes ? [(id: 4, payload: frames)] : []
        )
        return Data(MP4Fixture.zeros(64) + tail)
    }

    @Test("an Insta360 IMU integrates on the video's clock, about the body axis its gyroscope names")
    func insta360() throws {
        let track = try #require(try Insta360MotionReader.read(MediaDataSource(Self.insta360File())))
        let rate = 1475.0 / 32768 * 2000
        #expect(Approx.equal(track.startTime, 0.0028, tolerance: 1e-9))
        // IMU x is body x: the gyroscope turns the camera about it, gravity stays on it.
        let turned = track.rotation(at: 1.0028)
        #expect(Self.angle(turned, Mat3.rotationX(rate * 1.0 * Self.degree)) < 0.2)
        #expect(Approx.equal(track.worldDown, Vec3(1, 0, 0), tolerance: 1e-9))
        #expect(track.samples.count <= 205)
    }

    /// Measured on an X5 at 59.94 fps: the record of the frames' times begins
    /// 5–7 frames before the video's first frame, whose time is metadata field 24; image motion agrees with the gyroscope only on that
    /// clock (about 100 ms late on the first stamp's).
    @Test("an Insta360's clock starts at the first frame metadata field 24 names, not at the first frame time")
    func insta360FirstFrameField() throws {
        let firstFrame = 1_000_000 + 33_333 * 3
        let file = Self.insta360File(firstFrameTime: firstFrame)
        let track = try #require(try Insta360MotionReader.read(MediaDataSource(file)))
        let rate = 1475.0 / 32768 * 2000
        #expect(Approx.equal(track.startTime, Double(1_002_800 - firstFrame) * 1e-6, tolerance: 1e-9))
        let turned = track.rotation(at: Double(1_002_800 + 1_000_000 - firstFrame) * 1e-6)
        #expect(Self.angle(turned, Mat3.rotationX(rate * 1.0 * Self.degree)) < 0.2)
    }

    @Test("a field 24 outside the frames' times is not believed")
    func insta360FirstFrameFieldOutOfRange() throws {
        let file = Self.insta360File(firstFrameTime: 9_000_000)
        let track = try #require(try Insta360MotionReader.read(MediaDataSource(file)))
        #expect(Approx.equal(track.startTime, 0.0028, tolerance: 1e-9))
    }

    @Test("without the frames' times, an Insta360's IMU starts the clock")
    func insta360WithoutFrameTimes() throws {
        let track = try #require(try Insta360MotionReader.read(MediaDataSource(Self.insta360File(withFrameTimes: false))))
        #expect(track.startTime == 0)
    }

    @Test("samples microseconds apart are microseconds, milliseconds apart milliseconds")
    func timeUnits() {
        #expect(Insta360MotionReader.secondsPerTick([0, 1000, 2000, 3000]) == 1e-6)
        #expect(Insta360MotionReader.secondsPerTick([0, 5000, 10000]) == 1e-6)
        #expect(Insta360MotionReader.secondsPerTick([0, 1, 2, 3]) == 1e-3)
        #expect(Insta360MotionReader.secondsPerTick([0, 5, 10]) == 1e-3)
    }

    @Test("no trailer, or a trailer without an IMU record, has no motion")
    func insta360Missing() throws {
        #expect(try Insta360MotionReader.read(MediaDataSource(Data(MP4Fixture.zeros(512)))) == nil)
        let bare = Insta360Stub.indexedTail(metadata: Insta360Stub.x5Metadata())
        #expect(try Insta360MotionReader.read(MediaDataSource(Data(MP4Fixture.zeros(64) + bare))) == nil)
    }

    // MARK: - GoPro

    @Test("a GoPro's CORI takes the world into the camera; its attitude is the inverse, on every frame")
    func goPro() throws {
        let track = try #require(try GoProMotionReader.read(MediaDataSource(GoProStub.turningFile()))?.attitude)
        #expect(track.samples.map(\.time) == [0, 0.25, 0.5, 0.75, 1, 1.25, 1.5, 1.75])
        #expect(Self.angle(track.rotation(at: 1.25), Mat3.rotationZ(-25 * Self.degree)) < 0.05)
        #expect(Approx.equal(track.worldDown, Vec3(0, 1, 0), tolerance: 1e-3))
    }

    @Test("a GoPro's attitude and gravity stop at the telemetry budget boundary")
    func goProTelemetryBudget() throws {
        let source = BatchCountingSource(GoProStub.turningFile())
        let packets = try MP4SampleTable.samples(source, entry: "gpmd")
        let first = try #require(packets.first)
        let cut = try #require(try GoProMotionReader.read(source, maximumBytes: first.size))
        let full = try #require(try GoProMotionReader.read(source))
        #expect(source.batchSizes == [1, 2])

        let data = SphericalMotionData(track: cut.attitude, gravity: cut.gravity)
        let complete = SphericalMotionData(track: full.attitude, gravity: full.gravity)
        #expect(data.attitudeEndsAt == 0.75)
        #expect(data.gravity?.down(at: 0.75) != nil)
        #expect(data.gravity?.down(at: 1.5) == nil)
        #expect(complete.gravity?.down(at: 1.5) != nil)

        // Cut short is part of what was read: the same samples of a complete file are another value.
        let gravity = try #require(cut.gravity)
        let sameSamplesWithoutTruncation = GoProGravityTimeline(samples: gravity.samples)
        #expect(SphericalMotionData(track: nil, gravity: gravity)
            != SphericalMotionData(track: nil, gravity: sameSamplesWithoutTruncation))
    }

    // MARK: - DJI

    /// A header sample, then frames at 50 fps whose attitude (field 3.2.9,
    /// w x y z) turns about z by 0.1 rad a frame.
    private static func djiFile(frames: Int = 6) -> Data {
        let pb = Insta360Stub.self
        var payloads: [[UInt8]] = [pb.pbBytesField(1, pb.pbStringField(1, "dvtm_oq101.proto"))]
        for index in 1...frames {
            let a = Double(index) * 0.1
            let attitude = pb.pbFloatField(1, cos(a / 2)) + pb.pbFloatField(2, 0) + pb.pbFloatField(3, 0) + pb.pbFloatField(4, sin(a / 2))
            let camera = pb.pbBytesField(9, attitude) + pb.pbBytesField(10, pb.pbFloatField(4, -1))
            payloads.append(pb.pbBytesField(3, pb.pbBytesField(1, pb.pbVarintField(1, 2)) + pb.pbBytesField(2, camera)))
        }
        return MP4Fixture.metadataFile(entry: "djmd", payloads: payloads, ticks: 20, timescale: 1000)
    }

    @Test("an Osmo 360's attitude is read frame by frame, w first, its header skipped")
    func dji() throws {
        let track = try #require(try DJIMotionReader.read(MediaDataSource(Self.djiFile())))
        #expect(track.samples.count == 6)
        #expect(Approx.equal(track.startTime, 0.02, tolerance: 1e-12))
        #expect(Self.angle(track.rotation(at: 0.06), Mat3.rotationZ(0.3)) < 1e-4)
        #expect(track.worldDown == Vec3(0, 0, -1))
    }

    /// Counts the reads a reader makes one at a time against those it batches.
    nonisolated private final class BatchCountingSource: MediaByteSource, @unchecked Sendable {
        let base: MediaDataSource
        private let lock = NSLock()
        private var singles: [Int] = []
        private var batches: [Int] = []
        init(_ data: Data) { base = MediaDataSource(data) }
        var length: Int64 { base.length }
        var singleReadSizes: [Int] { lock.withLock { singles } }
        var batchSizes: [Int] { lock.withLock { batches } }
        func read(at offset: Int64, count: Int) throws -> Data {
            lock.withLock { singles.append(count) }
            return try base.read(at: offset, count: count)
        }
        func read(_ ranges: [Range<Int64>]) throws -> [Data] {
            lock.withLock { batches.append(ranges.count) }
            return try ranges.map { try base.read(at: $0.lowerBound, count: Int($0.count)) }
        }
    }

    @Test("an Osmo 360's frames are asked for as one batch, not one read a frame")
    func djiBatches() throws {
        let source = BatchCountingSource(Self.djiFile(frames: 40))
        let track = try #require(try DJIMotionReader.read(source))
        #expect(track.samples.count == 40)
        #expect(source.batchSizes == [41])
        // The container's headers and moov only; never a frame's sample.
        #expect(source.singleReadSizes.allSatisfy { $0 != 0 } && source.singleReadSizes.count < 8)
    }

    @Test("the layout picks the reader; a stitched picture has no motion")
    func dispatch() throws {
        #expect(!SphericalMotionReader.mayHaveMotion(.equirectangular(.full)))
        #expect(try SphericalMotionReader.read(MediaDataSource(GoProStub.turningFile()), layout: .equirectangular(.full)) == nil)
        let geometry = GoProEACGeometry(trackWidth: 4096, trackHeight: 1344)
        let goPro = SphericalLayout.goProEAC(geometry, faceTracks: FaceTrackPair(first: 1, second: 6))
        #expect(try SphericalMotionReader.read(MediaDataSource(GoProStub.turningFile()), layout: goPro) != nil)
        let dji = SphericalLayout.dualFisheye(.twoTracks(lens0: 1, lens1: 2), DJICamdBox.nominalOsmo360())
        #expect(SphericalMotionReader.mayHaveMotion(dji))
        #expect(try SphericalMotionReader.read(MediaDataSource(Self.djiFile()), layout: dji) != nil)
        // An Insta360 without IMU gravity has no record to read.
        let nominal = SphericalLayout.dualFisheye(.sideBySide(trackID: 1), Insta360Calibration.nominalX3(frameSquare: 2880))
        #expect(!SphericalMotionReader.mayHaveMotion(nominal))
    }

    @Test("a GoPro's attitude and gravity timeline come from one pass over its packets")
    func goProAttitudeAndGravityInOnePass() throws {
        let bytes = GoProStub.fileWithGravity(packetCount: 300, cameraOrientation: true)
        let source = BatchRecordingSource(bytes)
        let telemetry = try #require(try GoProMotionReader.read(source))
        let attitude = try #require(telemetry.attitude)
        let gravity = try #require(telemetry.gravity)
        #expect(attitude.samples.last?.time == 299.5)
        #expect(gravity.samples.last?.time == 299.5)
        #expect(source.batches == [256, 44], "every packet read once, for both")
        // Through the layout's dispatch, as a caller reads it.
        let layout = try #require(try SphericalProbeRequest(
            pathExtension: "360",
            videoTracks: [.init(id: 1, width: 4096, height: 1344), .init(id: 6, width: 4096, height: 1344)]
        ).inspect(reading: MediaDataSource(bytes)).layout)
        let data = try #require(try SphericalMotionReader.read(MediaDataSource(bytes), layout: layout))
        #expect(data.hasAttitude && data.gravity == gravity)
    }
}
