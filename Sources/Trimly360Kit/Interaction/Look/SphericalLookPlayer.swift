//
//  SphericalLookPlayer.swift
//  Trimly360Kit
//
//  What a look gesture asks of the player whose picture it turns: where it looks, what
//  a drag there edits, and to show, keep or drop the draft. Clips are known by the
//  caller's own ids.
//

import Foundation

/// The paths a recording wrote, by target
/// (``SphericalViewTimeline/changedPaths(since:)``).
public typealias SphericalPathChanges<ClipID: Hashable & Sendable> = [SphericalViewTimeline<ClipID>.Target: SphericalViewPath]

/// The player a look gesture turns the picture of. The caller implements it over its
/// own player and the ``LiveSphericalView`` its composition reads.
///
/// A player that never records conforms to ``SphericalNonRecordingLookPlayer`` instead,
/// and writes only the other members. One that only shows a video, and stores nothing,
/// conforms to ``SphericalViewingPlayer`` and writes none of them.
///
/// ## Recording
///
/// A player that records keeps the drag in its ``LiveSphericalView``:
///
/// - ``beginSphericalRecording(_:commit:)`` and ``updateSphericalRecording(_:)`` set
///   ``LiveSphericalView/draft`` to `.recording(view)`. The preview presenter records
///   each frame it draws. While it draws none (``SphericalPreviewFrames/isPresenting``
///   is false, or there is no preview), call ``LiveSphericalView/recordShown(_:at:)``
///   with the player's time.
/// - ``isRecordingSphericalView`` is ``LiveSphericalView/isRecording``.
/// - ``endSphericalRecording(committing:)`` calls
///   ``LiveSphericalView/finishRecording(committing:_:)``. When committing, give
///   `recording.after.changedPaths(since: recording.before)` to `commit`, unless it is
///   empty; if `commit` answers false, set ``LiveSphericalView/timeline`` back to
///   `recording.before`.
/// - The player also ends a recording itself, committing, when playback stops or jumps.
@MainActor
public protocol SphericalLookPlayer<ClipID>: AnyObject {
    /// Your identifier of a clip; the compiler takes it from the members below. `Never`
    /// for a player without clips.
    associatedtype ClipID: Hashable & Sendable

    /// The time on screen now, in seconds on the clock of the source video. It has to
    /// be a number: an `AVPlayer` without an item has no time.
    var sphericalLookTime: Double { get }
    /// Whether a look gesture now records (playing) or point-edits (paused).
    var sphericalLookRecords: Bool { get }
    /// Whether a recording begun with ``beginSphericalRecording(_:commit:)`` is still
    /// running. The player may end it by itself, at a seek for example.
    var isRecordingSphericalView: Bool { get }
    /// The view shown at `seconds`, the draft included.
    func sphericalView(at seconds: Double) -> SphericalView
    /// What a drag that starts at `seconds` edits.
    func sphericalEditTarget(at seconds: Double) -> SphericalViewTimeline<ClipID>.Target
    /// The path `target` holds in the committed timeline.
    func sphericalPath(for target: SphericalViewTimeline<ClipID>.Target) -> SphericalViewPath
    /// A paused drag moved: show `view` on `target` at `seconds`, uncommitted, as the
    /// ``LiveSphericalView/draft`` `.point(view, on: target, at: seconds)` does.
    func updateSphericalViewDraft(_ view: SphericalView, for target: SphericalViewTimeline<ClipID>.Target, at seconds: Double)
    /// The paused drag ended: keep the view (it was committed;
    /// ``LiveSphericalView/commitDraft()``) or put the old one back (a nil draft).
    func endSphericalViewDraft(committing: Bool)
    /// A drag began while playing: show `view` at every time and record the frames
    /// shown. Call `commit` with the paths that changed when the recording ends; it
    /// answers whether they were kept.
    func beginSphericalRecording(_ view: SphericalView, commit: @escaping (SphericalPathChanges<ClipID>) -> Bool)
    /// The drag moved: show `view` from now on.
    func updateSphericalRecording(_ view: SphericalView)
    /// The drag ended: commit what was recorded, or drop it.
    func endSphericalRecording(committing: Bool)
}

/// A ``SphericalLookPlayer`` that never records: a drag while it plays is an edit of
/// the moment the drag began, as one while paused is.
///
/// It implements ``SphericalLookPlayer/sphericalLookRecords`` and the recording members,
/// so leave them out. A player that records conforms to ``SphericalLookPlayer`` itself,
/// and the compiler then asks it for every one of them.
@MainActor
public protocol SphericalNonRecordingLookPlayer<ClipID>: SphericalLookPlayer {}

private let notRecording = "A SphericalNonRecordingLookPlayer was asked to record. A player that records conforms to SphericalLookPlayer."

extension SphericalNonRecordingLookPlayer {
    /// False: every drag is a point edit.
    public var sphericalLookRecords: Bool { false }
    /// False: there is never a recording.
    public var isRecordingSphericalView: Bool { false }
    /// Not called for a player that does not record.
    public func beginSphericalRecording(_ view: SphericalView, commit: @escaping (SphericalPathChanges<ClipID>) -> Bool) {
        assertionFailure(notRecording)
    }
    /// Not called for a player that does not record.
    public func updateSphericalRecording(_ view: SphericalView) { assertionFailure(notRecording) }
    /// Not called for a player that does not record.
    public func endSphericalRecording(committing: Bool) { assertionFailure(notRecording) }
}
