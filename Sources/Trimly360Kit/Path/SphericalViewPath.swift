//
//  SphericalViewPath.swift
//  Trimly360Kit
//
//  The view as a function of source time: keys at source seconds, each either
//  easing into the next key or holding its view up to it. The yaw eases along the
//  shorter arc, pitch and FOV linearly; before the first key the first key's view
//  shows, from the last key on the last key's.
//
//  A path with one view everywhere is *constant*, and it is stored as one key at
//  0 with that view exactly as given — so a constant path is a `SphericalView` in
//  every respect, its record included (`SphericalViewPath+Codable.swift`). A
//  moving path's views are quantised to 0.01° when it is built, the precision its
//  record keeps, so a path equals itself after it was stored. Key times keep
//  their source precision, so a hard cut takes effect on its original frame.
//  A path can also be kept within a key budget (`SphericalViewPath+Budget.swift`).
//
//  The producers are pure edits that return a new path: the pause-time point edit
//  (`setting(_:at:)`), the playback recording (`recording(_:)`), a clip's range
//  (`slice(_:)`), and the angular simplification that keeps a recording small
//  (`SphericalViewPath+Simplify.swift`).
//
//  Pure logic: Foundation only.
//

import Foundation

/// The view as a function of time: one view for good, or keys the view moves
/// through.
///
/// Times are seconds on the clock of the source video, not of an export. A path is
/// a value: every edit gives a new one. Its angles are normalized, and those of a
/// moving path are rounded to 0.01°.
///
/// The encoded form is stable: a constant path as its ``SphericalView``, a moving
/// one as `{"keys": [{"t": …, "yaw": …, "pitch": …, "fov": …}, …]}`, with
/// `"hold": true` on a key that holds.
public nonisolated struct SphericalViewPath: Hashable, Sendable {
    /// A view at a time.
    public nonisolated struct Key: Hashable, Sendable {
        /// Seconds on the clock of the source video.
        public internal(set) var time: Double
        /// The view shown at that time.
        public internal(set) var view: SphericalView
        /// True: the view eases into the next key's; false: it holds up to
        /// the next key. The last key always holds.
        public internal(set) var easesToNext: Bool

        /// A key.
        ///
        /// - Parameters:
        ///   - time: Seconds on the clock of the source video.
        ///   - view: The view shown at that time.
        ///   - easesToNext: Whether the view moves towards the next key's, or
        ///     holds and jumps to it.
        public init(time: Double, view: SphericalView, easesToNext: Bool) {
            self.time = time
            self.view = view
            self.easesToNext = easesToNext
        }
    }

    /// One view the picture showed at one source time: what a recording is
    /// made of.
    public nonisolated struct Sample: Hashable, Sendable {
        var time: Double
        var view: SphericalView

        /// A shown view, at a time in seconds on the clock of the source video.
        public init(time: Double, view: SphericalView) {
            self.time = time
            self.view = view
        }
    }

    /// The keys: at least one, strictly increasing in time, the last one
    /// holding. A constant path has one, at time 0.
    public private(set) var keys: [Key]

    /// The constant path: `view` at every time.
    public init(_ view: SphericalView) {
        keys = [Key(time: 0, view: Self.stored(view), easesToNext: false)]
    }

    /// The path through `keys` in time order. Keys at a time that is not a
    /// finite number are dropped, of two at one time the later one in the
    /// array wins, and the last key holds. Nil when no key is left.
    ///
    /// A path whose keys all show the same view becomes the constant path of it.
    public init?(keys: [Key]) {
        let finite = keys.enumerated().filter { $0.element.time.isFinite }
        guard !finite.isEmpty else { return nil }
        // Stable: of equal times the later key comes later and wins below.
        let sorted = finite.sorted { ($0.element.time, $0.offset) < ($1.element.time, $1.offset) }.map(\.element)
        var cleaned: [Key] = []
        for key in sorted {
            if cleaned.last?.time == key.time { cleaned.removeLast() }
            cleaned.append(key)
        }
        self.init(canonical: cleaned)
    }

    /// The canonical form of keys already sorted, unique and finite in time:
    /// views stored, the last key holding, a path showing one view
    /// everywhere collapsed to the constant path, a moving path's angles
    /// quantised.
    private init(canonical keys: [Key]) {
        var keys = keys.map { Key(time: $0.time, view: Self.stored($0.view), easesToNext: $0.easesToNext) }
        keys[keys.count - 1].easesToNext = false
        if !Self.showsOneView(keys) {
            keys = keys.map { Key(time: $0.time, view: Self.quantized($0.view), easesToNext: $0.easesToNext) }
        }
        self.keys = Self.showsOneView(keys) ? [Key(time: 0, view: keys[0].view, easesToNext: false)] : keys
    }

    private static func showsOneView(_ keys: [Key]) -> Bool {
        keys.allSatisfy { $0.view == keys[0].view }
    }

    /// Whether the path shows one view at every time.
    public var isConstant: Bool {
        keys.count == 1
    }

    // MARK: - Reading

    /// The view at a source time. A time that is not a number reads as
    /// before the first key.
    public func view(at seconds: Double) -> SphericalView {
        guard let index = segmentIndex(at: seconds) else { return keys[0].view }
        let key = keys[index]
        guard key.easesToNext, index + 1 < keys.count else { return key.view }
        let next = keys[index + 1]
        let fraction = (seconds - key.time) / (next.time - key.time)
        return Self.interpolate(key.view, next.view, fraction: fraction)
    }

    /// The view `fraction` of the way from `a` to `b`: the yaw along the
    /// shorter arc (half a turn goes clockwise), pitch and FOV linearly.
    static func interpolate(_ a: SphericalView, _ b: SphericalView, fraction: Double) -> SphericalView {
        SphericalView(
            yawDegrees: a.yawDegrees + fraction * yawDelta(from: a.yawDegrees, to: b.yawDegrees),
            pitchDegrees: a.pitchDegrees + fraction * (b.pitchDegrees - a.pitchDegrees),
            fovDegrees: a.fovDegrees + fraction * (b.fovDegrees - a.fovDegrees)
        ).normalized
    }

    /// The signed turn from one yaw to another the short way, in (−180, 180].
    static func yawDelta(from a: Double, to b: Double) -> Double {
        var delta = (b - a).truncatingRemainder(dividingBy: 360)
        if delta > 180 { delta -= 360 }
        if delta <= -180 { delta += 360 }
        return delta
    }

    /// The index of the key whose segment holds `seconds` — the last key at
    /// or before it — or nil before the first key (or for NaN).
    private func segmentIndex(at seconds: Double) -> Int? {
        guard !seconds.isNaN, seconds >= keys[0].time else { return nil }
        var low = 0, high = keys.count - 1
        while low < high {
            let middle = (low + high + 1) / 2
            if keys[middle].time <= seconds { low = middle } else { high = middle - 1 }
        }
        return low
    }

    // MARK: - Edits

    /// Keep the motion up to `seconds`, then hold its view there. Interactive
    /// re-recording starts from this path so later keys from the old take
    /// cannot pull the picture back after the user releases the gesture.
    func holding(after seconds: Double) -> SphericalViewPath {
        guard seconds.isFinite else { return self }
        return SphericalViewPath(canonical: keys.filter { $0.time < seconds } + [
            Key(time: seconds, view: view(at: seconds), easesToNext: false),
        ])
    }

    /// The path with one moment changed, as a drag on a paused picture does: the
    /// picture at `seconds` becomes `view`.
    ///
    /// A constant path turns as a whole. Inside a holding stretch — and
    /// before the first key or from the last key on, which hold too — the
    /// key the stretch starts from turns, so the whole stretch turns with no
    /// unexpected switch point. Inside an easing stretch a key at `seconds`
    /// is set (added, or replaced when one is there) and the motion passes
    /// through it. A time that is not a number edits nothing.
    public func setting(_ view: SphericalView, at seconds: Double) -> SphericalViewPath {
        guard !seconds.isNaN else { return self }
        guard !isConstant else { return SphericalViewPath(view) }
        var edited = keys
        guard let index = segmentIndex(at: seconds) else {
            edited[0].view = view
            return SphericalViewPath(canonical: edited)
        }
        let key = keys[index]
        if !key.easesToNext || key.time == seconds {
            edited[index].view = view
        } else {
            edited.insert(Key(time: seconds, view: view, easesToNext: true), at: index + 1)
        }
        return SphericalViewPath(canonical: edited)
    }

    /// The playback recording: the samples, in time order, replace every key
    /// from the first sample's time to the last's and ease into each other;
    /// the last sample holds up to the next key kept after the recording (or
    /// for ever). The keys before and after are kept as they are, so a
    /// recording that starts on the view the picture showed leaves the time
    /// before it unchanged. Samples at a time that is not a finite number
    /// are dropped, of two at one time the later one in the array wins; no
    /// samples change nothing.
    ///
    /// `rejoiningOldPath` is the punch-out of a continuous gesture: instead
    /// of holding the released view up to the next kept key and snapping onto
    /// it there, the released view holds for `rejoinHoldSeconds`, then eases
    /// over `rejoinSeconds` into the path's own view at the end of that
    /// transition (read from this path as it was, so the motion after it is
    /// the old motion), both shortened to fit the gap to the next kept key.
    /// With no key kept after the recording there is nothing to rejoin: the
    /// last view holds for ever.
    func recording(_ samples: [Sample], rejoiningOldPath: Bool = false) -> SphericalViewPath {
        let recorded = SphericalViewPath(keys: samples.map { Key(time: $0.time, view: $0.view, easesToNext: true) })
        guard let recorded, let start = samples.lazy.map(\.time).filter(\.isFinite).min(),
              let end = samples.lazy.map(\.time).filter(\.isFinite).max()
        else { return self }
        var recordedKeys = recorded.isConstant
            ? [Key(time: start, view: recorded.keys[0].view, easesToNext: start < end)]
                + (start < end ? [Key(time: end, view: recorded.keys[0].view, easesToNext: false)] : [])
            : recorded.keys
        let before = keys.filter { $0.time < start }
        let after = keys.filter { $0.time > end }
        if rejoiningOldPath, let next = after.first {
            let gap = next.time - end
            let hold = min(Self.rejoinHoldSeconds, gap / 3)
            let holdEnd = end + hold
            let rejoinTime = holdEnd + min(Self.rejoinSeconds, gap - hold)
            let released = recordedKeys[recordedKeys.count - 1].view
            // The released view holds, then eases into the old path's value at
            // `rejoinTime`, from where the old path goes on as it was.
            if end < holdEnd, holdEnd < next.time {
                recordedKeys.append(Key(time: holdEnd, view: released, easesToNext: true))
            }
            if holdEnd < rejoinTime, rejoinTime < next.time - 1e-6 {
                let easing = segmentIndex(at: rejoinTime).map { keys[$0].easesToNext } ?? false
                recordedKeys.append(Key(time: rejoinTime, view: view(at: rejoinTime), easesToNext: easing))
            }
        }
        return SphericalViewPath(canonical: before + recordedKeys + after)
    }

    /// How long a punched-out recording's released view holds, and how long
    /// it then takes to ease back into the old path (seconds; both are
    /// shortened to fit the gap to the next key).
    static let rejoinHoldSeconds = 0.5
    static let rejoinSeconds = 1.0

    /// How many keys of `old` after the edited part are gone from this path: the
    /// later motion an edit replaced, for telling the user. The edited part ends
    /// at the last key of this path that `old` does not have. Zero for a
    /// continuous recording, which rejoins the old motion.
    public func laterKeysLost(from old: SphericalViewPath) -> Int {
        let oldKeys = Set(old.keys)
        guard let lastNew = keys.last(where: { !oldKeys.contains($0) }) else { return 0 }
        let kept = Set(keys.map(\.time))
        return old.keys.filter { $0.time > lastNew.time && !kept.contains($0.time) }.count
    }

    /// The part of the path over `range`, with a key at each bound showing
    /// the path's view there: what a clip cut from the video keeps.
    ///
    /// The view inside the range is unchanged; before the range
    /// the start's view shows, after it the end's. A slice of an instant is
    /// the constant path of the view at it.
    public func slice(_ range: ClosedRange<Double>) -> SphericalViewPath {
        if range.lowerBound == range.upperBound {
            return SphericalViewPath(view(at: range.lowerBound))
        }
        var sliced: [Key] = []
        if range.lowerBound.isFinite {
            let easing = segmentIndex(at: range.lowerBound).map { keys[$0].easesToNext } ?? false
            sliced.append(Key(time: range.lowerBound, view: view(at: range.lowerBound), easesToNext: easing))
        }
        sliced += keys.filter { $0.time > range.lowerBound && $0.time < range.upperBound }
        if range.upperBound.isFinite {
            sliced.append(Key(time: range.upperBound, view: view(at: range.upperBound), easesToNext: false))
        }
        guard !sliced.isEmpty else { return self }
        return SphericalViewPath(canonical: sliced)
    }

    // MARK: - Stored values

    /// A view as a path stores it: normalised.
    static func stored(_ view: SphericalView) -> SphericalView {
        view.normalized
    }

    /// Steps per degree a moving path keeps: 0.01°.
    static let stepsPerDegree = 100.0

    /// A stored view on the 0.01° grid; a yaw of −180 wraps to 180. Dividing
    /// last lands on the nearest double to n / 100, so the grid is stable
    /// under a second pass and a decimal record.
    static func quantized(_ view: SphericalView) -> SphericalView {
        func round(_ value: Double) -> Double { (value * stepsPerDegree).rounded() / stepsPerDegree }
        var yaw = round(view.yawDegrees)
        if yaw <= -180 { yaw += 360 }
        return SphericalView(yawDegrees: yaw, pitchDegrees: round(view.pitchDegrees), fovDegrees: round(view.fovDegrees))
    }
}
