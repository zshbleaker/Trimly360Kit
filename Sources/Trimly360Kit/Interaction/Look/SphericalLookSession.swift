//
//  SphericalLookSession.swift
//  Trimly360Kit
//
//  The running look gesture on a 360° player: which inputs are down (a drag and a
//  pinch can overlap), the `SphericalLookGesture` they feed, and the draft pushed
//  into the player. Nothing here stores anything per frame: the player shows the
//  draft, and the one commit comes when the last input lifts.
//
//  Which draft is the transport's: paused, a point edit at the time the gesture
//  began; playing, a recording of the frames shown while the finger moves.
//  Playback that pauses or resumes under the finger — or a recording the player
//  ended (a seek, another clip selected) — commits what was done and goes on as
//  the other kind from the picture on screen, in the same gesture.
//

import Foundation
import Observation

/// The paths a recording wrote, by target
/// (``SphericalViewTimeline/changedPaths(since:)``).
public typealias SphericalPathChanges = [SphericalViewTimeline<UUID>.Target: SphericalViewPath]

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
public protocol SphericalLookPlayer: AnyObject {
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
    func sphericalEditTarget(at seconds: Double) -> SphericalViewTimeline<UUID>.Target
    /// The path `target` holds in the committed timeline.
    func sphericalPath(for target: SphericalViewTimeline<UUID>.Target) -> SphericalViewPath
    /// A paused drag moved: show `view` on `target` at `seconds`, uncommitted, as the
    /// ``LiveSphericalView/draft`` `.point(view, on: target, at: seconds)` does.
    func updateSphericalViewDraft(_ view: SphericalView, for target: SphericalViewTimeline<UUID>.Target, at seconds: Double)
    /// The paused drag ended: keep the view (it was committed;
    /// ``LiveSphericalView/commitDraft()``) or put the old one back (a nil draft).
    func endSphericalViewDraft(committing: Bool)
    /// A drag began while playing: show `view` at every time and record the frames
    /// shown. Call `commit` with the paths that changed when the recording ends; it
    /// answers whether they were kept.
    func beginSphericalRecording(_ view: SphericalView, commit: @escaping (SphericalPathChanges) -> Bool)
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
public protocol SphericalNonRecordingLookPlayer: SphericalLookPlayer {}

private let notRecording = "A SphericalNonRecordingLookPlayer was asked to record. A player that records conforms to SphericalLookPlayer."

extension SphericalNonRecordingLookPlayer {
    /// False: every drag is a point edit.
    public var sphericalLookRecords: Bool { false }
    /// False: there is never a recording.
    public var isRecordingSphericalView: Bool { false }
    /// Not called for a player that does not record.
    public func beginSphericalRecording(_ view: SphericalView, commit: @escaping (SphericalPathChanges) -> Bool) {
        assertionFailure(notRecording)
    }
    /// Not called for a player that does not record.
    public func updateSphericalRecording(_ view: SphericalView) { assertionFailure(notRecording) }
    /// Not called for a player that does not record.
    public func endSphericalRecording(committing: Bool) { assertionFailure(notRecording) }
}

/// What a look gesture needs from its surroundings.
@MainActor
public struct SphericalLookContext {
    let player: any SphericalLookPlayer
    /// Commits a paused drag: `target`'s path shows the view at the source
    /// time. False when the edit was refused.
    let commit: (SphericalView, Double, SphericalViewTimeline<UUID>.Target) -> Bool
    /// Commits a recording's paths. False when the edit was refused.
    let commitRecording: (SphericalPathChanges) -> Bool
    /// The double tap / double click (`SphericalLookGesture.reset(for:path:)`).
    let reset: () -> Void

    /// The surroundings of a gesture.
    ///
    /// - Parameters:
    ///   - player: The player whose picture turns.
    ///   - commit: Stores a drag made while paused: the path of the target shows the
    ///     view at the time in seconds. Answers false when the edit was refused; the
    ///     picture then goes back.
    ///   - commitRecording: Stores the paths a drag made while playing changed.
    ///     Answers false when the edit was refused.
    ///   - reset: Called for a double tap, to put the view back: a clip's to the
    ///     video's, the video's to the front.
    public init(
        player: any SphericalLookPlayer,
        commit: @escaping (SphericalView, Double, SphericalViewTimeline<UUID>.Target) -> Bool,
        commitRecording: @escaping (SphericalPathChanges) -> Bool,
        reset: @escaping () -> Void
    ) {
        self.player = player
        self.commit = commit
        self.commitRecording = commitRecording
        self.reset = reset
    }
}

/// The look gesture that is running on a 360° picture.
///
/// ``SwiftUICore/View/sphericalLookGestures(enabled:session:context:cropWidth:onHoldChanged:)``
/// feeds it with drags, pinches and the scroll wheel. A pointer the caller tracks
/// itself, such as the touch surface of an Apple TV remote, goes in through
/// ``pointerMoved(dx:dy:viewportWidth:in:)`` and its companions. Keep one per picture.
@MainActor
@Observable
public final class SphericalLookSession {
    /// A session without a gesture.
    public init() {}

    typealias Gesture = SphericalLookGesture<UUID>

    enum Input: Hashable { case drag, pinch, wheel, pointerZoom }

    /// How many double taps were ignored because the clip has a recorded motion,
    /// which one stray tap must not wipe. Watch it to say why nothing happened.
    public private(set) var ignoredResetCount = 0
    /// How many gestures began editing a clip — a point edit aimed at one, or
    /// a recording that started inside one. Once per gesture, and once more when
    /// playback starts or stops under it. Watch it to say that the clip changes.
    public private(set) var clipEditCount = 0
    /// The view the running gesture shows now; nil while none runs. It changes with
    /// every movement, so read it only in the small view that shows it.
    public private(set) var liveView: SphericalView?

    /// A scroll wheel has no "up": the session ends this long after its last
    /// tick, once the eased zoom has settled.
    static let wheelIdleSeconds = 0.35
    /// How often the eased wheel zoom steps: a 120 Hz display's frame.
    static let wheelFrameSeconds = 1.0 / 120

    /// What the running gesture drafts.
    private enum Mode: Equatable {
        /// Paused: a point edit at this source time.
        case point(at: Double)
        /// Playing: a recording; `started` once its first draft went out.
        case recording(started: Bool)
    }

    @ObservationIgnored private var gesture: Gesture?
    @ObservationIgnored private var mode: Mode = .point(at: 0)
    @ObservationIgnored private var inputs: Set<Input> = []
    /// Whether this gesture (since its last rebase) already counted in `clipEditCount`.
    @ObservationIgnored private var announcedClipEdit = false
    @ObservationIgnored private var wheelTask: Task<Void, Never>?
    @ObservationIgnored private var wheelZoom = SphericalWheelZoom()
    @ObservationIgnored private var lastWheelTick = ContinuousClock.now

    // MARK: - Inputs

    /// A single finger / the mouse moved: `translation` is the drag's total.
    func drag(dx: Double, dy: Double, viewportWidth: Double, in context: SphericalLookContext) {
        guard begin(.drag, viewportWidth: viewportWidth, in: context) else { return }
        gesture?.drag(dx: dx, dy: dy)
        publishDraft(in: context)
    }

    /// A pointer the caller tracks itself moved, as a drag does.
    ///
    /// - Parameters:
    ///   - dx: How far it moved to the right since it went down, in the unit of
    ///     `viewportWidth`.
    ///   - dy: How far it moved down.
    ///   - viewportWidth: The width of the picture; a drag across all of it turns the
    ///     view by three quarters of its field of view.
    ///   - context: The surroundings of the gesture.
    public func pointerMoved(dx: Double, dy: Double, viewportWidth: Double, in context: SphericalLookContext) {
        drag(dx: dx, dy: dy, viewportWidth: viewportWidth, in: context)
    }

    /// That pointer zoomed one more step: `factor` above 1 zooms in. It stops at the
    /// limits of the field of view, so the other way zooms back at once.
    public func pointerZoomed(by factor: Double, viewportWidth: Double, in context: SphericalLookContext) {
        guard begin(.pointerZoom, viewportWidth: viewportWidth, in: context) else { return }
        gesture?.zoom(by: factor)
        publishDraft(in: context)
    }

    /// That pointer lifted, which commits what it did, or was cancelled.
    public func pointerEnded(committing: Bool, in context: SphericalLookContext) {
        end(.drag, committing: committing, in: context)
        end(.pointerZoom, committing: committing, in: context)
    }

    /// A pinch's total scale so far.
    func pinch(scale: Double, viewportWidth: Double, in context: SphericalLookContext) {
        guard begin(.pinch, viewportWidth: viewportWidth, in: context) else { return }
        gesture?.pinch(scale: scale)
        publishDraft(in: context)
    }

    /// One scroll-wheel tick as a zoom factor (`> 1` zooms in). The tick is
    /// eased in over the next frames (`SphericalWheelZoom`) rather than
    /// applied at once, so neither the picture nor a recording steps.
    func wheel(factor: Double, viewportWidth: Double, in context: SphericalLookContext) {
        guard begin(.wheel, viewportWidth: viewportWidth, in: context) else { return }
        wheelZoom.add(factor)
        lastWheelTick = .now
        guard wheelTask == nil else { return }
        wheelTask = Task { [weak self] in
            let clock = ContinuousClock()
            var previous = clock.now
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(Self.wheelFrameSeconds))
                guard let self, !Task.isCancelled else { return }
                let now = clock.now
                let elapsed = now - previous
                previous = now
                if !self.wheelZoom.isSettled {
                    self.stepWheel(seconds: elapsed / .seconds(1), in: context)
                } else if now - self.lastWheelTick >= .seconds(Self.wheelIdleSeconds) {
                    self.wheelTask = nil
                    self.end(.wheel, committing: true, in: context)
                    return
                }
            }
        }
    }

    /// One input lifted. The last one commits (or discards) the view.
    func end(_ input: Input, committing: Bool, in context: SphericalLookContext) {
        guard inputs.remove(input) != nil else { return }
        if input == .wheel { stopWheel() }
        guard inputs.isEmpty, let gesture else { return }
        finish(gesture, committing: committing, in: context)
        self.gesture = nil
        liveView = nil
    }

    /// Drops the running gesture, when the picture goes away or changes to another
    /// file.
    public func cancel(in context: SphericalLookContext) {
        stopWheel()
        inputs.removeAll()
        if let gesture {
            finish(gesture, committing: false, in: context)
            self.gesture = nil
        }
        liveView = nil
    }

    /// The double tap / double click. A target whose path has a recorded
    /// motion does not respond.
    func reset(in context: SphericalLookContext) {
        let player = context.player
        let target = player.sphericalEditTarget(at: player.sphericalLookTime)
        guard Gesture.reset(for: target, path: player.sphericalPath(for: target)) != nil else {
            ignoredResetCount += 1
            return
        }
        context.reset()
    }

    // MARK: - Private

    /// One frame of the eased wheel zoom. At a FOV limit what is left is dropped.
    private func stepWheel(seconds: Double, in context: SphericalLookContext) {
        guard inputs.contains(.wheel), gesture != nil else { return stopWheel() }
        let factor = wheelZoom.step(seconds: seconds)
        guard factor != 1, let applied = gesture?.zoom(by: factor) else { return }
        if abs(applied - factor) > 1e-12 { wheelZoom.stop() }
        publishDraft(in: context)
    }

    private func stopWheel() {
        wheelTask?.cancel()
        wheelTask = nil
        wheelZoom.stop()
    }

    private func begin(_ input: Input, viewportWidth: Double, in context: SphericalLookContext) -> Bool {
        guard viewportWidth > 0 else { return false }
        if gesture == nil {
            let player = context.player
            let time = player.sphericalLookTime
            let target = player.sphericalEditTarget(at: time)
            gesture = Gesture(target: target, start: player.sphericalView(at: time), viewportWidth: viewportWidth)
            mode = player.sphericalLookRecords ? .recording(started: false) : .point(at: time)
            announcedClipEdit = false
        }
        inputs.insert(input)
        return true
    }

    private func publishDraft(in context: SphericalLookContext) {
        guard gesture != nil else { return }
        let player = context.player
        let records = player.sphericalLookRecords
        let switches = switch mode {
        case .point: records
        case let .recording(started): !records || (started && !player.isRecordingSphericalView)
        }
        if switches { rebase(in: context) }
        guard let gesture, gesture.hasMoved else { return }
        liveView = gesture.current
        switch mode {
        case let .point(time):
            announceClipEdit(gesture.target)
            player.updateSphericalViewDraft(gesture.current, for: gesture.target, at: time)
        case .recording(started: false):
            announceClipEdit(player.sphericalEditTarget(at: player.sphericalLookTime))
            player.beginSphericalRecording(gesture.current, commit: context.commitRecording)
            mode = .recording(started: true)
        case .recording(started: true):
            player.updateSphericalRecording(gesture.current)
        }
    }

    /// Playback paused or resumed under the gesture, or the player ended its
    /// recording: commit what the gesture did, and go on from the picture
    /// now as the edit the transport calls for.
    private func rebase(in context: SphericalLookContext) {
        guard var gesture else { return }
        finish(gesture, committing: true, in: context)
        let player = context.player
        let time = player.sphericalLookTime
        let target = player.sphericalEditTarget(at: time)
        gesture.rebase(target: target, start: player.sphericalView(at: time))
        self.gesture = gesture
        mode = player.sphericalLookRecords ? .recording(started: false) : .point(at: time)
        announcedClipEdit = false
    }

    /// The gesture's first draft goes out toward `target`: a clip's counts once.
    private func announceClipEdit(_ target: SphericalViewTimeline<UUID>.Target) {
        guard !announcedClipEdit, case .clip = target else { return }
        announcedClipEdit = true
        clipEditCount += 1
    }

    /// Ends what `gesture` drafted: committed (when it moved) or dropped.
    private func finish(_ gesture: Gesture, committing: Bool, in context: SphericalLookContext) {
        let player = context.player
        switch mode {
        case let .point(time):
            let accepted = committing && gesture.hasMoved && context.commit(gesture.current, time, gesture.target)
            player.endSphericalViewDraft(committing: accepted)
        case .recording(started: true):
            player.endSphericalRecording(committing: committing)
        case .recording(started: false):
            break
        }
    }
}
