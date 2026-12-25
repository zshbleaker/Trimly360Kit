//
//  DJIMotionReader.swift
//  Trimly360Kit
//
//  The attitude of an Osmo 360 recording: each sample of its `djmd` track
//  ("CAM meta", one per frame) is a protobuf whose field 3.2.9 is the
//  camera's fused attitude at that frame, a quaternion of four floats in the
//  order w, x, y, z, taking the IMU frame (x forward, y left, z up — the
//  frame `LensProjection.djiViewToWorld` maps the view into) into a world
//  whose z is up.
//
//  Measured on an Osmo 360 at 8K50 (samples of about 650 bytes): with w first, the
//  world's up seen from the camera agrees with field 3.2.10 (gravity in the
//  camera, about 1 g) at a mean cosine of 0.98 over a hand-held recording
//  whose attitude turned through 180°; with w last, 0.40. The first sample
//  carries the file's header instead and has no attitude. That the IMU's
//  forward is the calibration's — which gravity cannot tell — was measured by
//  image motion at the lens centres (phase correlation over
//  three frames): a 2.44° turn about IMU y shifts both lens
//  pictures 45 px vertically (f·θ = 44.7 px: a pitch, so y is the left axis,
//  not the front lens's axis), and a 4.58° turn about IMU z 84 px
//  horizontally. The camd lens quaternions (`DJICamdBox`, field 28) sit in yet
//  another frame, 90° about z from this one: do not take the IMU frame from them.
//
//  Pure logic: Foundation and simd only.
//

@_spi(Trimly360Kit) import TrimlyMediaKit
import Foundation
import simd

nonisolated enum DJIMotionReader {
    /// Most djmd bytes read: about 32 KB a second at 50 fps; beyond this
    /// every n-th frame is read.
    static let maxTelemetryBytes = 96 * 1024 * 1024
    private static let maxSampleBytes = 1024 * 1024
    /// Samples asked for at once: bounds the payloads held (~650 KB here).
    static let batchSamples = 1024
    private static let attitudePath = [3, 2]
    private static let attitudeField = 9

    static func read(_ source: any MediaByteSource) throws -> SphericalMotionTrack? {
        let all = try MP4SampleTable.samples(source, entry: "djmd")
        guard !all.isEmpty else { return nil }
        let total = all.reduce(0) { $0 + max(0, $1.size) }
        let step = max(1, (total + maxTelemetryBytes - 1) / maxTelemetryBytes)
        let wanted = all.enumerated().filter { index, sample in
            index % step == 0 && MP4SampleTable.fits(sample, length: source.length, maximumSize: maxSampleBytes)
        }.map(\.element)
        var samples: [SphericalMotionTrack.Sample] = []
        samples.reserveCapacity(wanted.count)
        // One small sample a frame, ~400 KB apart at 8K50: asked for in
        // batches, so that a source with a high latency can keep several in flight.
        for start in stride(from: 0, to: wanted.count, by: batchSamples) {
            let batch = wanted[start..<min(wanted.count, start + batchSamples)]
            let payloads = try source.read(batch.map { Int64($0.offset)..<(Int64($0.offset) + Int64($0.size)) })
            for (sample, payload) in zip(batch, payloads) {
                guard let attitude = attitude(payload) else { continue }
                samples.append(SphericalMotionTrack.Sample(time: sample.time, attitude: attitude))
            }
        }
        return SphericalMotionTrack(samples: samples, worldDown: Vec3(0, 0, -1))
    }

    /// Samples the probe tries for a first frame with an attitude: the header
    /// comes first and has none, the next one does.
    private static let maxStartSamples = 8

    /// Gravity in the IMU frame at the start of the recording, from the
    /// attitude of its first frame that has one: what the layout levels an
    /// Osmo 360 by (`LensCalibration.downBody`), as an Insta360 is by its mean
    /// gravity and a GoPro by its first GRAV. Only the heads of the djmd track's tables and a few small
    /// samples are read (`MP4SampleTable.firstSamples`). Nil without one;
    /// a track too large or a moov truncated is nil here too — the telemetry
    /// read reports it.
    static func startDown(_ source: any MediaByteSource) throws -> Vec3? {
        let samples: [MP4SampleTable.Sample]
        do {
            samples = try MP4SampleTable.firstSamples(source, entry: "djmd", count: maxStartSamples)
        } catch is MP4ReadError {
            return nil
        }
        let fitting = samples.filter { MP4SampleTable.fits($0, length: source.length, maximumSize: maxSampleBytes) }
        guard !fitting.isEmpty else { return nil }
        let payloads = try source.read(fitting.map { Int64($0.offset)..<(Int64($0.offset) + Int64($0.size)) })
        for payload in payloads {
            if let attitude = attitude(payload) { return downInIMUFrame(attitude) }
        }
        return nil
    }

    /// World down (the track's `worldDown`, −z) seen from the camera whose
    /// attitude is `attitude` (IMU frame → world).
    static func downInIMUFrame(_ attitude: simd_quatd) -> Vec3? {
        SphericalMath.normalized(Mat3(attitude).transposed.apply(Vec3(0, 0, -1)))
    }

    /// The attitude of one djmd sample, nil when it has none.
    static func attitude(_ payload: Data) -> simd_quatd? {
        guard let frame = ProtobufWireReader.path(payload, attitudePath),
              let message = ProtobufWireReader.lenientFields(frame)
                .first(where: { $0.number == attitudeField && $0.isLengthDelimited })?.bytes else { return nil }
        var parts = [0.0, 0, 0, 0]
        for field in ProtobufWireReader.lenientFields(message) where (1...4).contains(field.number) {
            guard let value = field.float32, value.isFinite else { return nil }
            parts[field.number - 1] = value
        }
        let q = simd_quatd(ix: parts[1], iy: parts[2], iz: parts[3], r: parts[0])
        let length = simd_length(q.vector)
        guard length > 0.5, length < 1.5 else { return nil }
        return simd_quatd(vector: q.vector / length)
    }
}
