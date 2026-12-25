//
//  SphericalCutShortReadTests.swift
//  Trimly360KitTests
//
//  A reader that stops at its byte limit gives what it would read of a file
//  that ends there, marked as cut short. Hosts keep such reads on disk; a
//  host's tests make one from a shorter file, because the limits are not
//  theirs to set.
//

import TrimlyMediaKitTestSupport
@_spi(Trimly360Kit) import TrimlyMediaKit
import Foundation
import simd
import Testing
@testable import Trimly360Kit

@Suite("Spherical reads cut short")
struct SphericalCutShortReadTests {
    /// An Insta360 trailer with raw 1 kHz IMU, the camera turning and swaying,
    /// and the times of 60 frames.
    private static func insta360(imuSamples: Int) -> Data {
        var metadata = Insta360Stub.x5Metadata(crop: true)
        metadata += Insta360Stub.pbVarintField(24, 1_099_999)
        metadata += Insta360Stub.pbVarintField(62, 1)
        metadata += Insta360Stub.pbBytesField(65, Insta360Stub.pbVarintField(1, 32) + Insta360Stub.pbVarintField(2, 2000))
        var imu: [UInt8] = []
        for index in 0..<imuSamples {
            let sway = (index % 200) - 100
            imu += Insta360Stub.u64le(1_002_800 + 1000 * index)
            imu += Insta360Stub.u16le(32768 - 1024) + Insta360Stub.u16le(32768 + sway) + Insta360Stub.u16le(32768 - sway / 2)
            imu += Insta360Stub.u16le(32768 + 1475 + sway) + Insta360Stub.u16le(32768 + 4 * sway) + Insta360Stub.u16le(32768 - 2 * sway)
        }
        var frames: [UInt8] = []
        for index in 0..<60 {
            frames += Insta360Stub.u64le(1_000_000 + 33_333 * index) + Insta360Stub.f64le(0.004)
        }
        let tail = Insta360Stub.indexedTail(metadata: metadata, imu: imu, padTo: 4096, extraRecords: [(id: 4, payload: frames)])
        return Data(MP4Fixture.zeros(64) + tail)
    }

    @Test("an Insta360's attitude")
    func insta360() throws {
        let cut = try #require(try Insta360MotionReader.read(MediaDataSource(Self.insta360(imuSamples: 1000)), maxImuBytes: 400 * 20))
        let short = try #require(try Insta360MotionReader.read(MediaDataSource(Self.insta360(imuSamples: 400))))
        #expect(cut.isTruncated && !short.isTruncated)
        let expected = SphericalMotionTrack(samples: short.samples, worldDown: short.worldDown, isTruncated: true)
        #expect(SphericalMotionData(track: cut) == SphericalMotionData(track: expected))
    }

    @Test("a GoPro's attitude and gravity")
    func goPro() throws {
        func file(_ packets: Int) -> MediaDataSource {
            MediaDataSource(GoProStub.fileWithGravity(packetCount: packets, cameraOrientation: true))
        }
        let cut = try #require(try GoProMotionReader.read(file(6), maximumBytes: 300))
        let short = try #require(try GoProMotionReader.read(file(3)))
        let (track, gravity) = (try #require(short.attitude), try #require(short.gravity))
        #expect(cut.attitude?.isTruncated == true && cut.gravity?.isTruncated == true)
        #expect(SphericalMotionData(track: cut.attitude, gravity: cut.gravity) == SphericalMotionData(
            track: SphericalMotionTrack(cleanSamples: track.samples, worldDown: track.worldDown, isTruncated: true),
            gravity: GoProGravityTimeline(cleanSamples: gravity.samples, isTruncated: true)
        ))
    }
}
