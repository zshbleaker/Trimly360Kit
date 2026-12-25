//
//  VideoTrackTiming.swift
//  TrimlyMediaKit
//
//  The frame duration a composition of a video track is given.
//

import AVFoundation
import CoreMedia
import Dispatch

public nonisolated enum VideoTrackTiming {
    /// The regular frame duration of `track`, nil when nothing says it.
    ///
    /// The track's shortest duration is an exact fraction (1001/30000), so it
    /// comes first. But a file cut between two frames starts with a sample of
    /// a few milliseconds, and a composition at that rate has hundreds of
    /// frames a second. A duration under half the average is therefore not
    /// believed, and the most common one of the first samples is taken.
    public static func frameDuration(of track: AVAssetTrack) async -> CMTime? {
        let shortest = try? await track.load(.minFrameDuration)
        let rate = try? await track.load(.nominalFrameRate)
        var samples: [CMTime] = []
        if let shortest, !isRegular(shortest, rate: rate), (try? await track.load(.canProvideSampleCursors)) == true {
            // A cursor can wait for the asset's resource loader, so it must
            // not block a thread of the cooperative pool.
            // Safety: nothing else uses the track until the block resumes.
            nonisolated(unsafe) let track = track
            samples = await withCheckedContinuation { continuation in
                DispatchQueue.global(qos: .utility).async {
                    continuation.resume(returning: firstDurations(of: track))
                }
            }
        }
        return frameDuration(shortest: shortest, rate: rate, samples: samples)
    }

    package static func frameDuration(shortest: CMTime?, rate: Float?, samples: [CMTime]) -> CMTime? {
        if let shortest, isRegular(shortest, rate: rate) { return shortest }
        var counts: [CMTime: Int] = [:]
        for sample in samples where isUsable(sample) { counts[sample, default: 0] += 1 }
        // Of two equally common durations, the longer one.
        if let common = counts.max(by: { ($0.value, $0.key) < ($1.value, $1.key) }) { return common.key }
        if let rate, rate > 0 {
            let timescale = (Double(rate) * 1000).rounded()
            if timescale > 0, timescale <= Double(Int32.max) { return CMTime(value: 1000, timescale: CMTimeScale(timescale)) }
        }
        return shortest.flatMap { isUsable($0) ? $0 : nil }
    }

    /// Not under half the average frame, with room for rounding. Variable-rate
    /// video has frames twice as fast as its average.
    private static func isRegular(_ duration: CMTime, rate: Float?) -> Bool {
        guard isUsable(duration) else { return false }
        guard let rate, rate > 0 else { return true }
        return duration.seconds * Double(rate) >= 0.5 - 1e-3
    }

    private static func isUsable(_ duration: CMTime) -> Bool {
        duration.isNumeric && duration.value > 0 && duration.timescale > 0
    }

    /// The irregular sample is the first or the last: 32 show the regular one.
    private static func firstDurations(of track: AVAssetTrack) -> [CMTime] {
        guard let cursor = track.makeSampleCursorAtFirstSampleInDecodeOrder() else { return [] }
        var durations = [cursor.currentSampleDuration]
        while durations.count < 32, cursor.stepInDecodeOrder(byCount: 1) == 1 {
            durations.append(cursor.currentSampleDuration)
        }
        return durations
    }
}
