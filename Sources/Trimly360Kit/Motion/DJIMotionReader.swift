//
//  DJIMotionReader.swift
//  Trimly360Kit
//
//  The attitude of an Osmo 360 recording: that of every frame of its `djmd`
//  track (`DJIAttitude` has the format), read in batches and within a budget.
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
    /// Samples asked for at once: bounds the payloads held (~650 KB here).
    static let batchSamples = 1024

    static func read(_ source: any MediaByteSource) throws -> SphericalMotionTrack? {
        let all = try MP4SampleTable.samples(source, entry: "djmd")
        guard !all.isEmpty else { return nil }
        let total = all.reduce(0) { $0 + max(0, $1.size) }
        let step = max(1, (total + maxTelemetryBytes - 1) / maxTelemetryBytes)
        let wanted = all.enumerated().filter { index, sample in
            index % step == 0 && MP4SampleTable.fits(sample, length: source.length, maximumSize: DJIAttitude.maxSampleBytes)
        }.map(\.element)
        var samples: [SphericalMotionTrack.Sample] = []
        samples.reserveCapacity(wanted.count)
        // One small sample a frame, ~400 KB apart at 8K50: asked for in
        // batches, so that a source with a high latency can keep several in flight.
        for start in stride(from: 0, to: wanted.count, by: batchSamples) {
            let batch = wanted[start..<min(wanted.count, start + batchSamples)]
            let payloads = try source.read(batch.map { Int64($0.offset)..<(Int64($0.offset) + Int64($0.size)) })
            for (sample, payload) in zip(batch, payloads) {
                guard let attitude = DJIAttitude.attitude(payload) else { continue }
                samples.append(SphericalMotionTrack.Sample(time: sample.time, attitude: attitude))
            }
        }
        return SphericalMotionTrack(samples: samples, worldDown: Vec3(0, 0, -1))
    }
}
