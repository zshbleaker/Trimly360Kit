//
//  LiveSphericalView.swift
//  Trimly360Kit
//
//  The view a stitching composition renders, read on every frame and written by
//  the player while the composition stays installed. It holds the clip timeline
//  the caller committed (one instruction over the whole file, the time → view
//  rule here, not a chain of instruction ranges) and the drag in flight, of one
//  of two kinds:
//  - paused, a *point* draft: a time reads what committing it would produce,
//    the point edit of its target's path (`SphericalViewPath.setting(_:at:)`)
//    — one clip, or the file's path and every clip following it;
//  - playing, a *recording*: no target — every time reads the finger's view,
//    so the picture follows the finger wherever the playhead goes — and the
//    surface that puts a frame on screen notes the view it drew it with
//    (`recordShown`). What is recorded is what was shown; finishing folds it
//    into the timeline, replacing only the range it covered on the targets it touched
//    (`SphericalViewTimeline.recording(_:kind:)`).
//

import Foundation

/// The view a composition renders, changed while it plays.
///
/// A composition keeps this object and asks it for the view of each frame, so
/// turning the picture needs no new composition. Set ``timeline`` to what is
/// committed, ``draft`` to the drag in flight, and ``motion`` to the
/// stabilization. After a change a paused frame has to be drawn again; that is
/// the player's to ask for.
///
/// ```swift
/// // A paused drag: show it, then keep it.
/// liveView.draft = .point(view, on: liveView.editTarget(at: time), at: time)
/// liveView.commitDraft()
///
/// // A drag while playing: record what is shown, then take the result.
/// liveView.draft = .recording(view)
/// liveView.recordShown(view, at: time)
/// let recording = liveView.finishRecording(committing: true)
/// ```
///
/// `ClipID` is your own identifier of a clip. A player whose videos are not cut has none,
/// and writes none: `LiveSphericalView()` is one without clips. A player with clips names
/// the type, `LiveSphericalView<Clip.ID>()`.
///
/// All members may be used from any thread.
//
// Safety: every mutable field (`committed`, `pending`, the recording buffers,
// `effective`, `motionCorrection` and the counters) is read and written only
// through `locked { }`, i.e. while the one `lock` is held — the compositor
// thread and the main actor share this box under it; nothing else is stored.
public nonisolated final class LiveSphericalView<ClipID: Hashable & Sendable>: SphericalShownViewRecorder, @unchecked Sendable {
    /// The timeline of clips the view is read from.
    public typealias Timeline = SphericalViewTimeline<ClipID>

    /// A drag that has not been committed: what kind, and the view.
    public nonisolated struct Draft: Hashable, Sendable {
        nonisolated enum Kind: Hashable, Sendable {
            /// Paused: the point edit of `target`'s path at source time `at`.
            case point(Timeline.Target, at: Double)
            /// Playing: the view at every time, each shown frame recorded.
            case recording
        }

        var kind: Kind
        var view: SphericalView

        init(_ kind: Kind, view: SphericalView) {
            self.kind = kind
            self.view = view
        }

        /// A drag while paused: `target`'s path edited at one time, as
        /// ``SphericalViewPath/setting(_:at:)`` does.
        ///
        /// - Parameters:
        ///   - view: The view dragged to.
        ///   - target: What the drag edits
        ///     (``LiveSphericalView/editTarget(at:)`` where it began).
        ///   - seconds: The time of the paused frame on the source's clock.
        public static func point(_ view: SphericalView, on target: Timeline.Target, at seconds: Double) -> Draft {
            Draft(.point(target, at: seconds), view: view)
        }

        /// A drag while playing: `view` is shown at every time, and the frames
        /// reported with ``LiveSphericalView/recordShown(_:at:)`` are recorded.
        public static func recording(_ view: SphericalView) -> Draft {
            Draft(.recording, view: view)
        }

        /// What a point draft edits; nil while recording.
        var target: Timeline.Target? {
            guard case let .point(target, _) = kind else { return nil }
            return target
        }

        /// Whether this is a drag while playing.
        public var isRecording: Bool { kind == .recording }
    }

    /// A finished recording: the committed timeline before it, and with it.
    /// ``SphericalViewTimeline/changedPaths(since:)`` says what it changed.
    public nonisolated struct Recording: Hashable, Sendable {
        /// The timeline the recording started from.
        public let before: Timeline
        /// The same timeline with what was recorded.
        public let after: Timeline
    }

    private let lock = NSLock()
    private var committed: Timeline
    private var pending: Draft?
    /// What the surface showed under the recording draft, in order: the
    /// compacted samples, the batch being compacted, then the latest frames
    /// (a long recording at 120 Hz otherwise piles up every frame for the main
    /// actor to simplify when the finger lifts).
    private var compacted: [SphericalViewPath.Sample] = []
    private var compacting: [SphericalViewPath.Sample] = []
    private var shown: [SphericalViewPath.Sample] = []
    /// `committed` with `pending` applied — what a frame reads, kept ready so
    /// the per-frame read is a lookup, not a copy.
    private var effective: Timeline
    private var motionCorrection: SphericalMotionCorrection?
    /// Bumped whenever `committed` changes: a recording simplified against
    /// an older one is simplified again (`finishRecording`).
    private var revision = 0
    /// Bumped whenever `shown` starts over: the recording being finished is
    /// no longer the one in the box.
    private var recordingSerial = 0

    /// Shows one view at every time, until it has a ``timeline`` with clips.
    public convenience init(_ view: SphericalView = SphericalView(), motion: SphericalMotionCorrection? = nil) {
        self.init(SphericalViewPath(view), motion: motion)
    }

    /// Shows a path, its view at each time, steadied by `motion`, until it has a
    /// ``timeline`` with clips.
    public convenience init(_ path: SphericalViewPath, motion: SphericalMotionCorrection? = nil) {
        self.init(timeline: Timeline(entries: [], defaultPath: path), motion: motion)
    }

    init(timeline: Timeline, motion: SphericalMotionCorrection? = nil) {
        committed = timeline
        effective = timeline
        motionCorrection = motion
    }

    /// The stabilization and horizon lock of the file, read with each frame like
    /// the view. Nil for the layout's own levelling.
    public var motion: SphericalMotionCorrection? {
        get { locked { motionCorrection } }
        set { locked { motionCorrection = newValue } }
    }

    /// The committed clip timeline. Replacing it keeps a draft whose target
    /// is still in it and drops one whose clip is gone.
    public var timeline: Timeline {
        get { locked { committed } }
        set {
            locked {
                committed = newValue
                revision += 1
                if case let .clip(id)? = pending?.target, !committed.entries.contains(where: { $0.id == id }) {
                    pending = nil
                    restartRecording()
                }
                rebuild()
            }
        }
    }

    /// The drag in flight, if any. A recording keeps what it has recorded
    /// while it stays a recording; any other draft (or none) drops it —
    /// finishing a recording is `finishRecording(committing:)`.
    public var draft: Draft? {
        get { locked { pending } }
        set {
            locked {
                if newValue?.isRecording != true || pending?.isRecording != true { restartRecording() }
                pending = newValue.map { Draft($0.kind, view: $0.view.normalized) }
                rebuild()
            }
        }
    }

    /// Whether a drag is being recorded.
    public var isRecording: Bool {
        locked { pending?.isRecording == true }
    }

    /// The view at a time in seconds on the source's clock, the draft included.
    public func view(at seconds: Double) -> SphericalView {
        locked { resolve(at: seconds) }
    }

    /// The inputs for an asynchronous preview draw, captured with the identity
    /// of the recording it can contribute to.
    func previewState(at seconds: Double) -> (view: SphericalView, motion: SphericalMotionCorrection?, recordingID: Int?) {
        locked { (resolve(at: seconds), motionCorrection, pending?.isRecording == true ? recordingSerial : nil) }
    }

    /// Notes that the frame of source time `seconds` was put on screen through
    /// `view`. It is recorded while the draft is a recording, and ignored
    /// otherwise.
    public func recordShown(_ view: SphericalView, at seconds: Double) {
        recordShown(view, at: seconds, recordingID: nil)
    }

    /// The same for an asynchronous draw, which must still belong to the
    /// recording that was active when it started (`previewState(at:)`).
    ///
    /// Every `compactionBatch` frames the latest ones are thinned to
    /// `compactionToleranceDegrees` (`SphericalViewTimeline.compactingRecording`)
    /// on this thread, outside the lock the compositor reads under, so the
    /// main actor simplifies a bounded number of keys when the recording
    /// ends, however long it ran.
    func recordShown(_ view: SphericalView, at seconds: Double, recordingID: Int?) {
        let batch = locked { () -> (samples: [SphericalViewPath.Sample], timeline: Timeline, serial: Int)? in
            guard pending?.isRecording == true, seconds.isFinite,
                  recordingID == nil || recordingID == recordingSerial else { return nil }
            shown.append(SphericalViewPath.Sample(time: seconds, view: view))
            guard shown.count >= Self.compactionBatch, compacting.isEmpty else { return nil }
            compacting = shown
            shown = []
            return (compacting, committed, recordingSerial)
        }
        guard let batch else { return }
        let thinned = batch.timeline.compactingRecording(batch.samples, toleranceDegrees: Self.compactionToleranceDegrees)
        locked {
            // A recording that ended or restarted meanwhile already let go of it.
            guard recordingSerial == batch.serial else { return }
            compacted += thinned
            compacting = []
        }
    }

    /// Frames recorded before they are compacted: two seconds at 120 Hz.
    static var compactionBatch: Int { 240 }
    /// How far a compacted recording may stray from the frames it showed,
    /// before the recording's own simplification (`recordingToleranceDegrees`)
    /// adds its share.
    static var compactionToleranceDegrees: Double { 0.05 }

    /// The samples the recording in progress holds.
    var recordedSampleCount: Int {
        locked { compacted.count + compacting.count + shown.count }
    }

    /// Ends a recording.
    ///
    /// Only the recorded range of each path is replaced: after it the released
    /// view holds a moment, then eases back into the old path. The recorded
    /// samples are the frames shown when this was called; a frame drawn later is
    /// not part of it.
    ///
    /// - Parameters:
    ///   - committing: Whether to keep showing the result, until ``timeline`` is
    ///     set again. Otherwise the picture goes back to what it was.
    ///   - record: How the samples go into a timeline; by default
    ///     ``SphericalViewTimeline/recording(_:kind:writingClips:)`` as a
    ///     continuous motion. It may be called more than once, if ``timeline``
    ///     changes meanwhile.
    /// - Returns: The timeline before and after; nil when nothing was being
    ///   recorded, or the recording ended while this ran.
    //
    // Folding the samples in (the timeline's `recording`: RDP simplification,
    // re-run at twice the tolerance while a run has too many keys) runs outside
    // the lock the compositor and the surface read the view under every frame;
    // until the commit the picture keeps the recording's view. A timeline
    // committed meanwhile is not overwritten: the samples are folded into it
    // again, and after `finishAttempts` such races into it under the lock.
    public func finishRecording(
        committing: Bool,
        _ record: (Timeline, [SphericalViewPath.Sample]) -> Timeline = { $0.recording($1, kind: .continuous) }
    ) -> Recording? {
        guard var snapshot = locked({ recordingSnapshot() }) else { return nil }
        for _ in 0..<Self.finishAttempts {
            let after = record(snapshot.before, snapshot.samples)
            switch locked({ commitRecording(snapshot, after: after, committing: committing) }) {
            case let .finished(recording): return recording
            case .ended: return nil
            case let .moved(newer): snapshot = newer
            }
        }
        return locked {
            guard pending?.isRecording == true, recordingSerial == snapshot.serial else { return nil }
            let fresh = RecordingSnapshot(before: committed, samples: snapshot.samples, revision: revision, serial: recordingSerial)
            guard case let .finished(recording) = commitRecording(fresh, after: record(committed, snapshot.samples), committing: committing)
            else { return nil }
            return recording
        }
    }

    /// Folds outside the lock before folding under it (`finishRecording`).
    static var finishAttempts: Int { 3 }

    /// What a recording is folded from: the committed timeline, the samples
    /// shown, and the counters that say whether either moved since.
    private struct RecordingSnapshot {
        let before: Timeline
        let samples: [SphericalViewPath.Sample]
        let revision: Int
        let serial: Int
    }

    private enum RecordingCommit {
        case finished(Recording)
        /// The recording is not in the box any more.
        case ended
        /// The timeline changed: fold into this one.
        case moved(RecordingSnapshot)
    }

    /// Under the lock: the recording to finish, if the draft is one.
    private func recordingSnapshot() -> RecordingSnapshot? {
        guard pending?.isRecording == true else { return nil }
        return RecordingSnapshot(
            before: committed, samples: compacted + compacting + shown, revision: revision, serial: recordingSerial
        )
    }

    /// Under the lock: `after` (folded from `snapshot`) becomes the box's,
    /// unless the recording ended or the timeline moved meanwhile.
    private func commitRecording(_ snapshot: RecordingSnapshot, after: Timeline, committing: Bool) -> RecordingCommit {
        guard pending?.isRecording == true, recordingSerial == snapshot.serial else { return .ended }
        guard revision == snapshot.revision else {
            return .moved(RecordingSnapshot(before: committed, samples: snapshot.samples, revision: revision, serial: recordingSerial))
        }
        let recording = Recording(before: committed, after: after)
        if committing {
            committed = after
            revision += 1
        }
        pending = nil
        restartRecording()
        rebuild()
        return .finished(recording)
    }

    /// Under the lock: what is recorded from now on is a recording of its own.
    private func restartRecording() {
        compacted = []
        compacting = []
        shown = []
        recordingSerial += 1
    }

    /// What a drag at `seconds` edits, by the committed timeline, so that a drag
    /// does not change its own target.
    public func editTarget(at seconds: Double) -> Timeline.Target {
        locked { committed.editTarget(at: seconds) }
    }

    /// Folds a drag made while paused into ``timeline`` and clears the draft: the
    /// picture keeps the dragged view. It does nothing to a recording, which is
    /// ended with ``finishRecording(committing:_:)``.
    public func commitDraft() {
        locked {
            guard pending?.isRecording != true else { return }
            committed = effective
            revision += 1
            pending = nil
        }
    }

    /// Under the lock: a recording shows its view everywhere.
    private func resolve(at seconds: Double) -> SphericalView {
        if let pending, pending.isRecording { return pending.view }
        return effective.resolve(at: seconds)
    }

    private func rebuild() {
        var timeline = committed
        if let pending, case let .point(target, seconds) = pending.kind {
            timeline.setView(pending.view, at: seconds, for: target)
        }
        effective = timeline
    }

    private func locked<T>(_ body: () -> T) -> T {
        lock.lock()
        defer { lock.unlock() }
        return body()
    }
}

// What `LiveSphericalView(…)` means where nothing says which ids clips have: none.
nonisolated extension LiveSphericalView where ClipID == Never {
    /// Shows one view at every time, for a player without clips.
    public convenience init(_ view: SphericalView = SphericalView(), motion: SphericalMotionCorrection? = nil) {
        self.init(SphericalViewPath(view), motion: motion)
    }

    /// Shows a path, its view at each time, steadied by `motion`, for a player without
    /// clips.
    public convenience init(_ path: SphericalViewPath, motion: SphericalMotionCorrection? = nil) {
        self.init(timeline: Timeline(entries: [], defaultPath: path), motion: motion)
    }
}
