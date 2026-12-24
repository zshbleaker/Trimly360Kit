//
//  SphericalViewTimeline+Recording.swift
//  Trimly360Kit
//
//  The timeline's two path producers:
//
//  - a playback recording — the views the picture showed, frame by frame,
//    while a finger turned it — written into the paths of the targets those
//    frames belonged to (`recording(_:)`), so the time before and after the
//    recording, and every other target, keep what they showed;
//  - the path a new clip keeps (`path(over:)`): what the picture shows over
//    the clip's range, across every target it crosses, as one path of its own.
//
//  The targets are this timeline's (`editTarget(at:)`) — the rule of the
//  picture — so a recording lands where each of its frames was shown from. A
//  clip without a path of its own that a recording reaches gets one: the file's
//  path as it was, with the recording on it.
//
//  Pure logic: Foundation only.
//

import Foundation

nonisolated extension SphericalViewTimeline {
    /// One view the picture showed at one time.
    public typealias Sample = SphericalViewPath.Sample

    /// The angle a recording may be off its samples once simplified.
    static var recordingToleranceDegrees: Double { 0.2 }
    /// The most keys one recorded run keeps; more widens the tolerance
    /// (`SphericalViewPath.simplified(toleranceDegrees:maximumKeys:)`).
    static var recordingMaximumKeys: Int { 1_200 }
    /// The recorded samples in the order they were shown, cut wherever time
    /// does not go forward (a seek, a loop back): each stretch is a motion of
    /// its own. Of two samples at one time the later one is kept; times that
    /// are not finite are dropped.
    static func recordedSegments(_ samples: [Sample]) -> [[Sample]] {
        var segments: [[Sample]] = []
        var current: [Sample] = []
        for sample in samples where sample.time.isFinite {
            if let last = current.last {
                if sample.time == last.time {
                    current[current.count - 1] = sample
                    continue
                }
                if sample.time < last.time {
                    segments.append(current)
                    current = []
                }
            }
            current.append(sample)
        }
        if !current.isEmpty { segments.append(current) }
        return segments
    }

    /// What a recording is, which decides what happens to the target's old
    /// motion after it.
    public enum RecordingKind: Sendable {
        /// A drag, a pinch, a scroll-zoom: a motion over a time range. It
        /// replaces only the source-time range it covered (punch-in); after
        /// the punch-out the released view holds, then eases back into the
        /// target's old path, whose keys after that stay.
        case continuous
        /// A command such as a preset or an arrow key while playing: "look this way from now
        /// on". The target's old keys after the command are replaced, so the
        /// view holds from there.
        case discrete
    }

    /// The timeline with what was shown written into the paths it was shown
    /// from.
    ///
    /// Each run of samples that belongs to one target replaces that target's path
    /// between the run's first and last time, thinned to within 0.2° of every
    /// sample. A clip that follows the video's path gets one of its own. Time may
    /// go back, as in a loop: a later sample wins over an earlier one.
    ///
    /// - Parameters:
    ///   - samples: What was shown, in the order it was shown.
    ///   - kind: What happens to the old motion after the recording.
    ///   - writingClips: Whether clips are changed. Without it the samples shown
    ///     inside clips are dropped, so that a look begun outside of them stays
    ///     one however far playback carries it.
    public func recording(_ samples: [Sample], kind: RecordingKind = .continuous, writingClips: Bool = true) -> Self {
        var result = self
        // Trim once before applying runs: a loop must keep the new samples
        // recorded later in source time on its previous lap.
        if kind == .discrete {
            var starts: [Target: Double] = [:]
            for sample in samples where sample.time.isFinite {
                let target = editTarget(at: sample.time)
                if !writingClips, target != .fileDefault { continue }
                starts[target] = min(starts[target] ?? sample.time, sample.time)
            }
            for (target, start) in starts {
                // Read the original path even when the file default is also
                // being replaced and this clip was following it.
                result.setPath(path(for: target).holding(after: start), for: target)
            }
        }
        for segment in Self.recordedSegments(samples) {
            var runs: [(target: Target, samples: [Sample])] = []
            for sample in segment {
                let target = editTarget(at: sample.time)
                if runs.last?.target == target {
                    runs[runs.count - 1].samples.append(sample)
                } else {
                    runs.append((target, [sample]))
                }
            }
            for run in runs where writingClips || run.target == .fileDefault {
                // A clip that followed the file starts from the file's path as
                // the picture showed it, not as this recording leaves it.
                let base = result.ownPath(for: run.target) ?? defaultPath
                result.setPath(
                    base.recording(Self.simplified(run.samples), rejoiningOldPath: kind == .continuous),
                    for: run.target
                )
            }
        }
        return result
    }

    /// `samples` thinned to `toleranceDegrees` before they are recorded — a
    /// recording in progress keeps this instead of every frame it showed. Cut as `recording(_:kind:)` cuts them, by
    /// stretch and by this timeline's target, each run simplified on its own:
    /// every run's first and last sample, by which `recording` places it,
    /// stays. `recording` over the result is within `toleranceDegrees` more
    /// than its own tolerance of every original sample.
    func compactingRecording(_ samples: [Sample], toleranceDegrees: Double) -> [Sample] {
        var kept: [Sample] = []
        kept.reserveCapacity(samples.count)
        for segment in Self.recordedSegments(samples) {
            var run: [Sample] = []
            var target: Target?
            for sample in segment {
                let next = editTarget(at: sample.time)
                if next != target, !run.isEmpty {
                    kept += Self.simplified(run, toleranceDegrees: toleranceDegrees, maximumKeys: nil)
                    run = []
                }
                target = next
                run.append(sample)
            }
            kept += Self.simplified(run, toleranceDegrees: toleranceDegrees, maximumKeys: nil)
        }
        return kept
    }

    /// The paths that differ from `before`'s, by target: the file's, and each
    /// clip's own (a clip that now has one, or a different one). A clip that is
    /// in only one of the two is not compared.
    public func changedPaths(since before: Self) -> [Target: SphericalViewPath] {
        var changed: [Target: SphericalViewPath] = [:]
        if defaultPath != before.defaultPath { changed[.fileDefault] = defaultPath }
        for entry in entries {
            guard let path = entry.path,
                  let old = before.entries.first(where: { $0.id == entry.id }),
                  old.path != path
            else { continue }
            changed[.clip(entry.id)] = path
        }
        return changed
    }

    /// How many later keyframes this timeline lost against `before` across
    /// its changed paths (`SphericalViewPath.laterKeysLost(from:)`; a clip
    /// that followed the file is compared with the file's path): non-zero
    /// when an edit took over a target's future.
    func futureKeysReplaced(since before: Self) -> Int {
        changedPaths(since: before).reduce(0) { total, change in
            total + change.value.laterKeysLost(from: before.path(for: change.key))
        }
    }

    /// What the picture shows over `range` as one path: each stretch of the
    /// range through the path the timeline puts there, switching where the
    /// timeline switches. An instant is the constant path of its view. Give it to
    /// a clip that should keep looking as the video does now.
    public func path(over range: ClosedRange<Double>) -> SphericalViewPath {
        let start = range.lowerBound, end = range.upperBound
        guard start < end, start.isFinite, end.isFinite else { return SphericalViewPath(resolve(at: start)) }
        var bounds: Set<Double> = [start, end]
        for entry in entries {
            for bound in [entry.start, entry.end] where bound > start && bound < end { bounds.insert(bound) }
        }
        let sorted = bounds.sorted()
        // The path each stretch between bounds shows, neighbours showing one merged.
        var pieces: [(start: Double, end: Double, path: SphericalViewPath)] = []
        for (from, to) in zip(sorted, sorted.dropFirst()) {
            let shown = path(at: (from + to) / 2)
            if let last = pieces.last, last.path == shown {
                pieces[pieces.count - 1].end = to
            } else {
                pieces.append((from, to, shown))
            }
        }
        let endPath = path(at: end)
        if pieces.last?.path != endPath {
            pieces.append((end, end, endPath))
        }
        guard pieces.count > 1 else { return pieces[0].path.slice(start...end) }
        var keys: [SphericalViewPath.Key] = []
        for (index, piece) in pieces.enumerated() {
            // End this piece immediately before the switch. Its last view
            // holds until the next piece starts at the exact source time.
            let last = index < pieces.count - 1 ? piece.end.nextDown : piece.end
            let sliced = piece.path.slice(piece.start...last)
            guard !sliced.isConstant else {
                keys.append(.init(time: piece.start, view: sliced.keys[0].view, easesToNext: false))
                continue
            }
            keys += sliced.keys
        }
        return SphericalViewPath(keys: keys) ?? SphericalViewPath(resolve(at: start))
    }

    // MARK: - Private

    /// The path `target` holds of its own: the file's, or a clip's (nil when
    /// the clip follows the file or is not in the timeline).
    private func ownPath(for target: Target) -> SphericalViewPath? {
        switch target {
        case .fileDefault:
            return defaultPath
        case let .clip(id):
            return entries.first(where: { $0.id == id })?.path
        }
    }

    /// A run of samples as the keys a recording keeps: within the tolerance
    /// of every sample, the most keys `maximumKeys`. A constant result still
    /// spans the run's actual first and last sample times. Also what a
    /// recording in progress is compacted with (`LiveSphericalView`).
    static func simplified(
        _ run: [Sample],
        toleranceDegrees: Double = recordingToleranceDegrees,
        maximumKeys: Int? = recordingMaximumKeys
    ) -> [Sample] {
        guard run.count > 2,
              let path = SphericalViewPath(keys: run.map { .init(time: $0.time, view: $0.view, easesToNext: true) })
        else { return run }
        let simplified = path.simplified(toleranceDegrees: toleranceDegrees, maximumKeys: maximumKeys)
        if simplified.isConstant {
            // Time zero is how a constant path is stored. A recording still
            // needs both source times to locate the edit and its rejoin.
            let view = simplified.keys[0].view
            return [Sample(time: run[0].time, view: view), Sample(time: run[run.count - 1].time, view: view)]
        }
        return simplified.keys.map { Sample(time: $0.time, view: $0.view) }
    }
}
