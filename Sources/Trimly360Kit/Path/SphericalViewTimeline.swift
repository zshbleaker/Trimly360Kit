//
//  SphericalViewTimeline.swift
//  Trimly360Kit
//
//  Time → view, for a file cut into clips. Clips may overlap in time, so one
//  rule decides which path a moment shows and which path a drag edits — the same
//  rule, so what is seen is what is edited: the selected clip that contains the
//  time, else the containing clip with the smallest start (keep the clip already
//  covering the playhead), else the file's path. A clip without a path of its own
//  follows the file's but is still the edit target: a drag gives it one.
//
//  A paused playhead parked just past a clip's end is no place for a look to go
//  missing: with `endHoldTolerance` set (a frame, while paused), a time within it
//  after a clip's end that no clip contains belongs to that clip, for the picture
//  and for a drag alike. Leave it nil while playing, so that a run through the
//  end still leaves the clip.
//
//  Each target holds a `SphericalViewPath`: the view at a time is that path's
//  view at the time.
//
//  Generic over the clip's identifier, so that it knows nothing of a clip but its
//  range and its path.
//

import Foundation

/// Which view each moment of a video shows, when parts of it (clips) look their
/// own way.
///
/// A moment belongs to the selected clip that contains it, else to the
/// containing clip that starts first, else to the video as a whole. A video
/// without clips is a timeline with no entries. All times are seconds on the
/// clock of the source video.
public nonisolated struct SphericalViewTimeline<ID: Hashable & Sendable>: Hashable, Sendable {
    /// One clip: a range of the video, and how it looks.
    public nonisolated struct Entry: Hashable, Sendable {
        /// The caller's identifier of the clip.
        public internal(set) var id: ID
        /// The first moment of the clip, in seconds. The clip's range is
        /// [start, end); a still has start == end and owns exactly that instant.
        public internal(set) var start: Double
        /// The moment after the clip's last one.
        public internal(set) var end: Double
        /// The clip's own path; nil follows the file's.
        public internal(set) var path: SphericalViewPath?

        /// A clip.
        ///
        /// - Parameters:
        ///   - id: The caller's identifier, unique in the timeline.
        ///   - start: The first moment of the clip, in seconds.
        ///   - end: The moment after its last one. Equal to `start` for a still.
        ///   - path: The clip's own path; nil follows the video's.
        public init(id: ID, start: Double, end: Double, path: SphericalViewPath?) {
            self.id = id
            self.start = start
            self.end = end
            self.path = path
        }

        func contains(_ time: Double) -> Bool {
            time >= start && (time < end || time == start)
        }
    }

    /// What a drag at a time edits.
    public nonisolated enum Target: Hashable, Sendable {
        /// The path of a clip.
        case clip(ID)
        /// The path of the video as a whole: outside of clips, and in clips
        /// without a path of their own.
        case fileDefault
    }

    /// The clips, in any order.
    public internal(set) var entries: [Entry]
    /// Set while paused: a time no clip contains, at most this many seconds
    /// after a clip's end, belongs to that clip. Nil while playing.
    public var endHoldTolerance: Double?
    /// The file's path: outside clips, and in clips without one of their own.
    public internal(set) var defaultPath: SphericalViewPath
    /// The clip that wins where several contain a moment.
    public internal(set) var selectedID: ID?

    /// A timeline.
    ///
    /// - Parameters:
    ///   - entries: The clips; empty for a video that is not cut.
    ///   - defaultPath: The path of the video as a whole.
    ///   - selectedID: The clip that wins where several contain a moment.
    public init(entries: [Entry], defaultPath: SphericalViewPath, selectedID: ID? = nil) {
        self.entries = entries
        self.defaultPath = defaultPath
        self.selectedID = selectedID
    }

    /// The entry a time belongs to: the selected one when it contains the
    /// time, else the containing one with the smallest start.
    private func entry(at time: Double) -> Entry? {
        if let selectedID, let selected = entries.first(where: { $0.id == selectedID && $0.contains(time) }) {
            return selected
        }
        // One pass, no array: this is asked for every playhead sample.
        var best: Entry?
        for entry in entries where entry.contains(time) {
            if let current = best, current.start <= entry.start { continue }
            best = entry
        }
        if best == nil, let tolerance = endHoldTolerance {
            // Paused just past an end: the clip that ended there, the first by start.
            for entry in entries where entry.end > entry.start && time >= entry.end && time - entry.end <= tolerance {
                if let current = best, current.start <= entry.start { continue }
                best = entry
            }
        }
        return best
    }

    /// What a drag at `time` edits: the owner of the moment, also when it has no
    /// path of its own yet.
    public func editTarget(at time: Double) -> Target {
        entry(at: time).map { .clip($0.id) } ?? .fileDefault
    }

    /// The view shown at `time`.
    public func resolve(at time: Double) -> SphericalView {
        path(at: time).view(at: time)
    }

    /// The path a time shows through: its entry's own, else the file's.
    func path(at time: Double) -> SphericalViewPath {
        entry(at: time)?.path ?? defaultPath
    }

    /// The path a target holds now — a clip without one shows the file's.
    /// A clip that is not in the timeline reads as the file's.
    public func path(for target: Target) -> SphericalViewPath {
        switch target {
        case .fileDefault:
            return defaultPath
        case let .clip(id):
            return entries.first(where: { $0.id == id })?.path ?? defaultPath
        }
    }

    /// Writes `view` as the whole of `target`'s path (a constant path): the
    /// clip's own, or the file's. A clip that is not in the timeline changes
    /// nothing.
    mutating func setView(_ view: SphericalView, for target: Target) {
        setPath(SphericalViewPath(view), for: target)
    }

    /// The pause-time point edit (`SphericalViewPath.setting(_:at:)`):
    /// `target`'s path — a clip without one starts from the file's — shows
    /// `view` at `seconds`.
    /// On a constant path this is `setView(_:for:)`.
    mutating func setView(_ view: SphericalView, at seconds: Double, for target: Target) {
        setPath(path(for: target).setting(view, at: seconds), for: target)
    }

    /// Writes `path` where `target` points. A clip that is not in the
    /// timeline changes nothing.
    public mutating func setPath(_ path: SphericalViewPath, for target: Target) {
        switch target {
        case .fileDefault:
            defaultPath = path
        case let .clip(id):
            guard let index = entries.firstIndex(where: { $0.id == id }) else { return }
            entries[index].path = path
        }
    }
}
