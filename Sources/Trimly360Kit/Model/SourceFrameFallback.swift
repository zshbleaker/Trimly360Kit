//
//  SourceFrameFallback.swift
//  Trimly360Kit
//
//  What the compositor does when a lens track has no frame at the time it
//  composes: the two tracks of a GoPro .360 end a frame apart, and AVFoundation
//  hands a custom compositor nil source frames around seeks. Failing the request
//  on a nil fails the whole player item, so a missing frame takes the same
//  track's last one — if it is recent (within `maximumAge`, one or two frames)
//  and not from the future. A composition time that goes backwards is a seek:
//  what was kept belongs after it, so it is dropped.
//
//  Pure and generic over the frame, so the rules are tested without CoreVideo;
//  the compositor keeps one of these per instance, behind its render queue.
//

import Foundation

nonisolated struct SourceFrameFallback<Frame> {
    /// The oldest frame, in seconds before the composition time, that may
    /// stand in for a missing one.
    let maximumAge: Double
    private var kept: [Int32: (frame: Frame, time: Double)] = [:]
    private var missingSince: [Int32: Double] = [:]
    private var lastTime = -Double.infinity

    init(maximumAge: Double = 0.1) {
        self.maximumAge = maximumAge
    }

    /// The frames to compose at `time`, one per track of `delivered` in its
    /// order: the delivered frame, else the track's last frame when recent
    /// enough, else nil. On an export request, `requiredFrom` is the start
    /// of the selected range. Report the first track missing beyond the grace
    /// period, including one that has never delivered a frame.
    mutating func resolve(
        time: Double,
        delivered: [(track: Int32, frame: Frame?)],
        requiredFrom: Double? = nil
    ) -> (frames: [Frame?], reused: Int, missingTrack: Int32?) {
        if time < lastTime { reset() }
        lastTime = time
        var reused = 0
        var missingTrack: Int32?
        let frames = delivered.map { entry -> Frame? in
            if let frame = entry.frame {
                kept[entry.track] = (frame, time)
                missingSince[entry.track] = nil
                return frame
            }
            let previous = kept[entry.track]
            if let requiredFrom {
                let start = missingSince[entry.track, default: max(requiredFrom, previous?.time ?? time)]
                missingSince[entry.track] = start
                if missingTrack == nil, time - start > maximumAge { missingTrack = entry.track }
            }
            guard let previous,
                  previous.time <= time,
                  time - previous.time <= maximumAge else { return nil }
            reused += 1
            return previous.frame
        }
        return (frames, reused, missingTrack)
    }

    /// Forget every frame kept, as after the composition changed.
    mutating func reset() {
        kept.removeAll()
        missingSince.removeAll()
        lastTime = -.infinity
    }
}
