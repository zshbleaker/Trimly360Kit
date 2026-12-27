//
//  SphericalKeyframeTimes.swift
//  Trimly360Kit
//
//  Where a 360° still is asked for. Every still of a 360° file is rendered
//  through the stitch composition, and
//  `AVAssetImageGenerator` decodes a composition at the **exact** requested
//  time whatever tolerance it is given — measured on macOS 27.2 / M4 Pro
//  (`SphericalFilmstripDecodeSpike`, 2026-11-24): an X5 `.insv` (two 3840²
//  HEVC lens tracks, a key frame every 2.002 s) landed 0.000 s from every
//  filmstrip slot with `.seconds(0.5)` and with `.nearestKeyframe` alike, at
//  218 ms a tile — each tile decoded both lenses from the preceding key frame.
//  On an iPhone that was 43.6 s for the 60 tiles of an 87 s file, and every
//  other pass that asks for a tolerance (posters, text, subjects, clip
//  posters) paid the same walk.
//
//  So a 360° reader resolves its tolerance itself, against the lens track's
//  sample table (no media bytes read): each time moves into the nearest key
//  frame within the tolerance, and a key frame decodes alone (55 ms a tile
//  with `.nearestKeyframe`). A flat file's generator already does this.
//

import AVFoundation
import Foundation

public nonisolated enum SphericalKeyframeTimes {
    /// Each of `times` at the nearest of `keyframes` (ascending) no further
    /// than `bound` away — the earlier on a tie — or where it was. Ascending
    /// times stay ascending.
    public static func snapped(_ times: [Double], keyframes: [Double], within bound: Double) -> [Double] {
        guard !keyframes.isEmpty else { return times }
        return times.map { time in
            // First key frame after `time`; the candidates are it and the one before.
            var low = 0
            var high = keyframes.count
            while low < high {
                let mid = (low + high) / 2
                if keyframes[mid] <= time { low = mid + 1 } else { high = mid }
            }
            let candidates = [low > 0 ? keyframes[low - 1] : nil, low < keyframes.count ? keyframes[low] : nil]
                .compactMap { $0 }
            guard let nearest = candidates.min(by: { abs($0 - time) < abs($1 - time) }),
                  abs(nearest - time) <= bound else { return time }
            return nearest
        }
    }

    /// The key frames of `track` either side of each of `times`, ascending,
    /// read from the sample table. Each is the **middle** of the key frame's
    /// display interval, not its start: readers ask at 1/600 s, and 2.002 s
    /// rounds to 2.00167 s — the frame before the key frame, which decodes a
    /// whole GOP (measured: 317 ms a tile against 218 ms unsnapped). Empty when
    /// the track has no sample cursor; the times are then decoded where they are.
    public static func keyframes(of track: AVAssetTrack, around times: [Double]) -> [Double] {
        // No `canProvideSampleCursors` check: it is macOS-only, and a track
        // without cursors answers `makeSampleCursor` with nil anyway.
        var found = Set<Double>()
        for time in times {
            let at = CMTime(seconds: time, preferredTimescale: 600)
            if let before = keyFrame(of: track, at: at, step: -1) { found.insert(before) }
            if let after = keyFrame(of: track, at: at, step: 1) { found.insert(after) }
        }
        return found.filter(\.isFinite).sorted()
    }

    /// The middle of the key frame at or before (`step` −1) or after (`step` 1)
    /// the frame `time` falls on; `nil` when there is none that way.
    private static func keyFrame(of track: AVAssetTrack, at time: CMTime, step: Int64) -> Double? {
        guard let cursor = track.makeSampleCursor(presentationTimeStamp: time) else { return nil }
        if step > 0 || !cursor.currentSampleSyncInfo.sampleIsFullSync.boolValue {
            repeat {
                if cursor.stepInDecodeOrder(byCount: step) == 0 { return nil }
            } while !cursor.currentSampleSyncInfo.sampleIsFullSync.boolValue
        }
        let start = cursor.presentationTimeStamp
        let duration = cursor.currentSampleDuration
        guard start.isNumeric else { return nil }
        return start.seconds + (duration.isNumeric ? duration.seconds / 2 : 0)
    }

    /// A resolver with a maximum offset in seconds:
    /// each time into the nearest key frame of `track` within it. `nil` for
    /// an exact request, which stays exact.
    public static func resolver(track: AVAssetTrack, maximumOffset bound: Double) -> (@Sendable (CMTime) -> CMTime)? {
        guard bound > 0 else { return nil }
        let box = TrackBox(track)
        return { time in
            guard time.isNumeric else { return time }
            let seconds = time.seconds
            // `Self.` keeps the static method out of the way of a `keyframes`
            // local; without it some Swift 6.3 toolchains cannot infer `withTrack`'s `T`.
            let nearby = box.withTrack { Self.keyframes(of: $0, around: [seconds]) }
            let resolved = snapped([seconds], keyframes: nearby, within: bound)[0]
            return resolved == seconds ? time : CMTime(seconds: resolved, preferredTimescale: 600)
        }
    }

    /// The track for a resolver that readers call from any thread: cursors are
    /// made one at a time.
    ///
    /// Safety: `AVAssetTrack` is not Sendable, but `track` is an immutable `let`
    /// that is only ever used inside `withTrack`, which holds `lock` for the whole
    /// call, so no two threads touch it at once. (`Mutex<AVAssetTrack>` cannot be
    /// built from a caller-owned track.)
    private final class TrackBox: @unchecked Sendable {
        private let track: AVAssetTrack
        private let lock = NSLock()
        init(_ track: AVAssetTrack) { self.track = track }
        func withTrack<T>(_ body: (AVAssetTrack) -> T) -> T {
            lock.lock()
            defer { lock.unlock() }
            return body(track)
        }
    }
}
