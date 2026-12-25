//
//  Insta360MotionStreamingTests.swift
//  Trimly360KitTests
//
//  The Insta360 IMU record is fused from chunks, not from one buffer, and an
//  attitude track that stops before the recording does says so.
//

import TrimlyMediaKitTestSupport
@_spi(Trimly360Kit) import TrimlyMediaKit
import Foundation
import simd
import Testing
@testable import Trimly360Kit

@Suite("Insta360 motion streaming")
struct Insta360MotionStreamingTests {
    /// `count` raw 1 kHz samples whose gyroscope sways, so a chunk boundary
    /// that dropped or repeated a sample would change the attitude.
    private static func file(samples count: Int) -> Data {
        var metadata = Insta360Stub.x5Metadata()
        metadata += Insta360Stub.pbVarintField(62, 1)
        metadata += Insta360Stub.pbBytesField(65, Insta360Stub.pbVarintField(1, 32) + Insta360Stub.pbVarintField(2, 2000))
        var imu: [UInt8] = []
        for index in 0..<count {
            let sway = Int((300 * sin(Double(index) * 0.01)).rounded())
            imu += Insta360Stub.u64le(1_000_000 + 1000 * index)
            imu += Insta360Stub.u16le(32768 - 1024) + Insta360Stub.u16le(32768) + Insta360Stub.u16le(32768)
            imu += Insta360Stub.u16le(32768 + 900 + sway) + Insta360Stub.u16le(32768 + sway / 2) + Insta360Stub.u16le(32768 - sway)
        }
        let tail = Insta360Stub.indexedTail(metadata: metadata, imu: imu, padTo: 4096)
        return Data(MP4Fixture.zeros(64) + tail)
    }

    private static func samplesEqual(_ a: SphericalMotionTrack, _ b: SphericalMotionTrack) -> Bool {
        a.samples.count == b.samples.count && zip(a.samples, b.samples).allSatisfy {
            $0.time == $1.time && $0.attitude.vector == $1.attitude.vector
        } && a.worldDown == b.worldDown
    }

    @Test("fusing the record in small chunks gives exactly the attitude of one big read")
    func chunkedFusionEqualsWholeBuffer() throws {
        let data = Self.file(samples: 3000)
        let whole = try #require(try Insta360MotionReader.read(
            MediaDataSource(data), chunkSamples: 1_000_000
        ))
        for chunk in [1, 7, 64, 2999, 3000] {
            let chunked = try #require(try Insta360MotionReader.read(MediaDataSource(data), chunkSamples: chunk))
            #expect(Self.samplesEqual(whole, chunked), "chunk of \(chunk) samples")
            #expect(!chunked.isTruncated)
        }
    }

    @Test("a record longer than the read limit gives a track that knows it ends early")
    func recordBeyondTheLimitIsTruncated() throws {
        let data = Self.file(samples: 3000)
        let track = try #require(try Insta360MotionReader.read(
            MediaDataSource(data), maxImuBytes: 1000 * 20, chunkSamples: 128
        ))
        #expect(track.isTruncated)
        // 1000 samples: the last at 0.999 s after the first one's stamp.
        #expect(Approx.equal(track.endTime - track.startTime, 0.999, tolerance: 1e-6))
        #expect(track.covers(0.5))
        #expect(!track.covers(track.endTime + 0.5))
        // Smoothing and decimating keep the fact.
        #expect(track.smoothed(timeConstant: 0.6).isTruncated)
        #expect(track.decimated(maximumRate: 10).isTruncated)

        let whole = try #require(try Insta360MotionReader.read(MediaDataSource(data)))
        #expect(!whole.isTruncated)
        #expect(whole.covers(whole.endTime + 100), "a complete track clamps at its ends as before")
    }

    @Test("a truncated track is part of the telemetry's identity")
    func truncationChangesTheDigest() throws {
        let data = Self.file(samples: 1000)
        let full = try #require(try Insta360MotionReader.read(MediaDataSource(data)))
        let cut = SphericalMotionTrack(samples: full.samples, worldDown: full.worldDown, isTruncated: true)!
        #expect(SphericalMotionData(track: full) != SphericalMotionData(track: cut))
    }
}
