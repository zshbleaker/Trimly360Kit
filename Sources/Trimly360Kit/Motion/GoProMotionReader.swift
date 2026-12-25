//
//  GoProMotionReader.swift
//  Trimly360Kit
//
//  The telemetry of a GoPro .360 recording, each gpmd packet within budget read
//  once: GPMF `CORI`, the camera's orientation since the recording started (one
//  quaternion a frame, already fused by the camera), with `IORI` (the image's
//  orientation in the camera) and `GRAV` (gravity in the camera) beside it in
//  the same packet. One packet a second, about 12 KB on a MAX, so a frame's
//  attitude is never interpolated across a second. The same pass decodes the
//  gravity timeline that levels each frame (in the EAC face-table frame, as
//  `GoProGravityReader` decodes it), so the packets are read only once.
//  Format: https://github.com/gopro/gpmf-parser
//
//  Frames: CORI's matrix R_C takes world vectors into the camera (measured on
//  a MAX: R_Cᵀ · GRAV stays within about 1° of one direction for a whole
//  recording while GRAV itself turns 23°; R_C · GRAV spreads 14°–25°). IORI's
//  R_I takes camera vectors into the image, as `GoProGravityReader` applies it.
//  So the image frame (before EAC's y flip) turns into the world by R_Cᵀ · R_Iᵀ,
//  and gravity in the world is R_Cᵀ · GRAV. On the MAX that was measured IORI is
//  the identity; a MAX 2's has not been seen.
//
//  Pure logic: Foundation and simd only.
//

@_spi(Trimly360Kit) import TrimlyMediaKit
import Foundation
import simd

nonisolated enum GoProMotionReader {
    /// What one read of the packets gives.
    nonisolated struct Telemetry: Sendable {
        /// The camera's attitude (CORI); nil without two usable samples.
        var attitude: SphericalMotionTrack?
        /// Gravity in the face-table frame (GRAV, IORI applied); nil without a usable sample.
        var gravity: GoProGravityTimeline?
    }

    /// Most gpmd bytes read: about 12 KB a second, so hours.
    static let maxTelemetryBytes = 64 * 1024 * 1024
    private static let maxPacketBytes = 1024 * 1024
    /// Packets asked for at once: bounds the payloads held (~3 MB on a MAX).
    private static let batchPackets = 256

    /// The attitude and the gravity timeline of the recording, or nil when it
    /// has neither.
    static func read(_ source: any MediaByteSource, maximumBytes: Int = maxTelemetryBytes) throws -> Telemetry? {
        var budget = maximumBytes
        var packets: [MP4SampleTable.Sample] = []
        var isTruncated = false
        for packet in try MP4SampleTable.samples(source, entry: "gpmd") {
            guard MP4SampleTable.fits(packet, length: source.length, maximumSize: maxPacketBytes) else { continue }
            // Keep a prefix. Taking smaller later packets could interpolate over
            // the unread interval and make the track look covered again.
            guard packet.size <= budget else {
                isTruncated = true
                break
            }
            budget -= packet.size
            packets.append(packet)
        }
        var samples: [SphericalMotionTrack.Sample] = []
        var gravitySamples: [GoProGravityTimeline.Sample] = []
        var worldGravity = Vec3(0, 0, 0)
        // One packet a second, megabytes apart: asked for in batches, so that a
        // source with a high latency can keep several in flight.
        for start in stride(from: 0, to: packets.count, by: batchPackets) {
            let batch = packets[start..<min(packets.count, start + batchPackets)]
            let payloads = try source.read(batch.map { Int64($0.offset)..<(Int64($0.offset) + Int64($0.size)) })
            for (packet, payload) in zip(batch, payloads) {
                read(
                    packet: packet, bytes: [UInt8](payload),
                    into: &samples, gravity: &gravitySamples, worldGravity: &worldGravity
                )
            }
        }
        let gravity = gravitySamples.isEmpty ? nil : GoProGravityTimeline(samples: gravitySamples, isTruncated: isTruncated)
        var attitude: SphericalMotionTrack?
        if let first = samples.first {
            // Without GRAV, an upright camera: down is the image's +y (EAC's −y).
            let down = SphericalMath.normalized(worldGravity) ?? simd_act(first.attitude, Vec3(0, 1, 0))
            attitude = SphericalMotionTrack(samples: samples, worldDown: down, isTruncated: isTruncated)
        }
        guard attitude != nil || gravity != nil else { return nil }
        return Telemetry(attitude: attitude, gravity: gravity)
    }

    private static func read(
        packet: MP4SampleTable.Sample, bytes: [UInt8],
        into samples: inout [SphericalMotionTrack.Sample],
        gravity: inout [GoProGravityTimeline.Sample], worldGravity: inout Vec3
    ) {
        let range = 0..<bytes.count
        let cameras = GoProGravityReader.values(bytes, key: "CORI", components: 4, range: range, depth: 0)
        let images = GoProGravityReader.values(bytes, key: "IORI", components: 4, range: range, depth: 0)
        let downs = GoProGravityReader.values(bytes, key: "GRAV", components: 3, range: range, depth: 0)
        gravity += GoProGravityReader.samples(of: packet, gravity: downs, orientations: images)
            .map { GoProGravityTimeline.Sample(time: $0.time, down: $0.down) }
        for (index, value) in cameras.enumerated() {
            guard let value, let camera = quaternion(value) else { continue }
            let image = images.count == cameras.count ? images[index].flatMap(quaternion) : nil
            let attitude = ((image ?? simd_quatd(ix: 0, iy: 0, iz: 0, r: 1)) * camera).conjugate
            let time = packet.time + packet.duration * Double(index) / Double(cameras.count)
            samples.append(SphericalMotionTrack.Sample(time: time, attitude: attitude))
            if downs.count == cameras.count, let down = downs[index],
               let unit = SphericalMath.normalized(Vec3(down[0], down[1], down[2])) {
                worldGravity += simd_act(camera.conjugate, unit)
            }
        }
    }

    private static func quaternion(_ value: [Double]) -> simd_quatd? {
        guard value.count == 4 else { return nil }
        let q = simd_quatd(ix: value[1], iy: value[2], iz: value[3], r: value[0])
        let length = simd_length(q.vector)
        guard length.isFinite, length > 0.5, length < 1.5 else { return nil }
        return simd_quatd(vector: q.vector / length)
    }
}
