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

    typealias Gesture = SphericalLookGesture<SphericalAnyClipID>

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
        let host = context.host
        let target = host.editTarget(at: host.player.sphericalLookTime)
        guard Gesture.reset(for: target, path: host.path(for: target)) != nil else {
            ignoredResetCount += 1
            return
        }
        host.reset()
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
            let target = context.host.editTarget(at: time)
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
            context.host.updateDraft(gesture.current, for: gesture.target, at: time)
        case .recording(started: false):
            announceClipEdit(context.host.editTarget(at: player.sphericalLookTime))
            context.host.beginRecording(gesture.current)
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
        let target = context.host.editTarget(at: time)
        gesture.rebase(target: target, start: player.sphericalView(at: time))
        self.gesture = gesture
        mode = player.sphericalLookRecords ? .recording(started: false) : .point(at: time)
        announcedClipEdit = false
    }

    /// The gesture's first draft goes out toward `target`: a clip's counts once.
    private func announceClipEdit(_ target: Gesture.Target) {
        guard !announcedClipEdit, case .clip = target else { return }
        announcedClipEdit = true
        clipEditCount += 1
    }

    /// Ends what `gesture` drafted: committed (when it moved) or dropped.
    private func finish(_ gesture: Gesture, committing: Bool, in context: SphericalLookContext) {
        let player = context.player
        switch mode {
        case let .point(time):
            let accepted = committing && gesture.hasMoved && context.host.commit(gesture.current, at: time, to: gesture.target)
            player.endSphericalViewDraft(committing: accepted)
        case .recording(started: true):
            player.endSphericalRecording(committing: committing)
        case .recording(started: false):
            break
        }
    }
}
