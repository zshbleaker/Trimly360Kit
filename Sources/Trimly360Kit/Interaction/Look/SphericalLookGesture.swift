//
//  SphericalLookGesture.swift
//  Trimly360Kit
//
//  One look gesture on a 360° player: it begins with what the drag edits
//  (`target`), the view it starts from and the viewport's width, takes the drag's
//  total translation and the pinch's scale (or incremental zoom factors from a
//  wheel), and says which view to draft. The arithmetic is
//  `SphericalView.dragged` / `zoomed`, so every platform shares it.
//
//  Pure on purpose: Foundation only. The views own the platform gestures and
//  the player owns the draft; this is the part between them.
//

import Foundation

nonisolated struct SphericalLookGesture<ID: Hashable & Sendable>: Sendable {
    typealias Target = SphericalViewTimeline<ID>.Target

    /// What a double tap does, by what the drag edits.
    nonisolated enum Reset: Hashable, Sendable {
        /// A clip follows the file default again.
        case clipFollowsDefault(ID)
        /// Outside clips: back to looking straight ahead.
        case defaultToFront
    }

    private(set) var target: Target
    private(set) var start: SphericalView
    let viewportWidth: Double
    private var dx = 0.0
    private var dy = 0.0
    private var scale = 1.0
    /// The inputs' totals when the gesture was last re-based: what moves
    /// the view is the input since then.
    private var baseDX = 0.0
    private var baseDY = 0.0
    private var baseScale = 1.0

    init(target: Target, start: SphericalView, viewportWidth: Double) {
        self.target = target
        self.start = start
        self.viewportWidth = viewportWidth
    }

    /// Whether any input has changed the view since the gesture began (or
    /// was re-based).
    var hasMoved: Bool { dx != baseDX || dy != baseDY || scale != baseScale }

    /// The view to draft now, and to commit on release.
    var current: SphericalView {
        // A little less turn per point makes framing easier, including when
        // playback changes under the finger and the gesture is re-based.
        let dragScale = 0.75
        return start.dragged(
            dx: (dx - baseDX) * dragScale,
            dy: (dy - baseDY) * dragScale,
            viewportWidth: viewportWidth
        ).zoomed(by: scale / baseScale)
    }

    /// The same inputs go on as a new edit: what
    /// was done so far has been committed, playback paused or resumed under
    /// the finger, and from here the drag edits `target` from `start` — the
    /// picture now, so the view does not jump.
    mutating func rebase(target: Target, start: SphericalView) {
        self.target = target
        self.start = start
        baseDX = dx
        baseDY = dy
        baseScale = scale
    }

    /// The drag's total translation so far, in points.
    mutating func drag(dx: Double, dy: Double) {
        guard dx.isFinite, dy.isFinite else { return }
        self.dx = dx
        self.dy = dy
    }

    /// A pinch's total scale so far (2 = twice as close).
    mutating func pinch(scale: Double) {
        guard scale > 0, scale.isFinite else { return }
        self.scale = scale
    }

    /// One more zoom step (wheel, magnify delta) on top of the earlier ones,
    /// stopped at the FOV limits so that zooming on past one leaves no dead
    /// travel to undo before zooming back moves the view. Returns the factor
    /// that was applied: less than asked for at a limit.
    @discardableResult
    mutating func zoom(by factor: Double) -> Double {
        guard factor > 0, factor.isFinite else { return 1 }
        // current FOV = start FOV · baseScale / scale (`current`; the drag keeps the FOV).
        let base = start.normalized.fovDegrees * baseScale
        let range = (base / SphericalView.fovRange.upperBound)...(base / SphericalView.fovRange.lowerBound)
        let from = min(max(scale, range.lowerBound), range.upperBound)
        let to = min(max(from * factor, range.lowerBound), range.upperBound)
        let applied = to / scale
        scale = to
        return applied
    }

    static func reset(for target: Target) -> Reset {
        switch target {
        case let .clip(id): .clipFollowsDefault(id)
        case .fileDefault: .defaultToFront
        }
    }

    /// The double tap on the picture for a target showing `path`: a clip's
    /// constant path steps back as `reset(for:)` says; a clip's path with a
    /// recorded motion does not respond — one stray tap must not wipe a
    /// recording. Outside clips there is nothing to protect: it always goes back
    /// to the front.
    static func reset(for target: Target, path: SphericalViewPath) -> Reset? {
        target == .fileDefault || path.isConstant ? reset(for: target) : nil
    }
}
