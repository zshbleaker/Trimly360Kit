//
//  SphericalLookContext.swift
//  Trimly360Kit
//
//  A gesture and its surroundings. The player and the two closures that store a look
//  speak of clips by the caller's ids. The running gesture (`SphericalLookSession`) is
//  kept as state by views that know nothing of clips, so it has no type for them: it
//  carries what it edits with the id wrapped up, and only here, where the type is
//  known, is it taken out again.
//

import Foundation

/// What a look gesture needs from its surroundings.
@MainActor
public struct SphericalLookContext {
    let host: any SphericalLookHost
    var player: any SphericalLookPlayer { host.player }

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
    public init<Player: SphericalLookPlayer>(
        player: Player,
        commit: @escaping (SphericalView, Double, SphericalViewTimeline<Player.ClipID>.Target) -> Bool,
        commitRecording: @escaping (SphericalPathChanges<Player.ClipID>) -> Bool,
        reset: @escaping () -> Void
    ) {
        host = SphericalLookPlayerHost(typedPlayer: player, commit: commit, commitRecording: commitRecording, reset: reset)
    }
}

/// A clip id of any type.
nonisolated struct SphericalAnyClipID: Hashable, Sendable {
    let base: any Hashable & Sendable

    static func == (a: Self, b: Self) -> Bool { AnyHashable(a.base) == AnyHashable(b.base) }
    func hash(into hasher: inout Hasher) { hasher.combine(AnyHashable(base)) }
}

/// The surroundings as the running gesture uses them.
@MainActor
protocol SphericalLookHost {
    typealias Target = SphericalViewTimeline<SphericalAnyClipID>.Target

    /// For everything that is not about a clip.
    var player: any SphericalLookPlayer { get }
    /// The double tap / double click (`SphericalLookGesture.reset(for:path:)`).
    var reset: () -> Void { get }

    func editTarget(at seconds: Double) -> Target
    func path(for target: Target) -> SphericalViewPath
    func updateDraft(_ view: SphericalView, for target: Target, at seconds: Double)
    /// Commits a paused drag: `target`'s path shows the view at the source
    /// time. False when the edit was refused.
    func commit(_ view: SphericalView, at seconds: Double, to target: Target) -> Bool
    /// Begins a recording that ends in the caller's own closure.
    func beginRecording(_ view: SphericalView)
}

@MainActor
struct SphericalLookPlayerHost<Player: SphericalLookPlayer>: SphericalLookHost {
    typealias PlayerTarget = SphericalViewTimeline<Player.ClipID>.Target

    let typedPlayer: Player
    let commit: (SphericalView, Double, PlayerTarget) -> Bool
    let commitRecording: (SphericalPathChanges<Player.ClipID>) -> Bool
    let reset: () -> Void

    var player: any SphericalLookPlayer { typedPlayer }

    func editTarget(at seconds: Double) -> Target {
        switch typedPlayer.sphericalEditTarget(at: seconds) {
        case .fileDefault: .fileDefault
        case let .clip(id): .clip(SphericalAnyClipID(base: id))
        }
    }

    func path(for target: Target) -> SphericalViewPath {
        typedPlayer.sphericalPath(for: unwrapped(target) ?? .fileDefault)
    }

    func updateDraft(_ view: SphericalView, for target: Target, at seconds: Double) {
        guard let target = unwrapped(target) else { return }
        typedPlayer.updateSphericalViewDraft(view, for: target, at: seconds)
    }

    func commit(_ view: SphericalView, at seconds: Double, to target: Target) -> Bool {
        guard let target = unwrapped(target) else { return false }
        return commit(view, seconds, target)
    }

    func beginRecording(_ view: SphericalView) {
        typedPlayer.beginSphericalRecording(view, commit: commitRecording)
    }

    /// Nil for a clip of another kind of player: one session was handed from one to the
    /// other in the middle of a gesture, which then edits nothing here.
    private func unwrapped(_ target: Target) -> PlayerTarget? {
        switch target {
        case .fileDefault: .fileDefault
        case let .clip(id): (id.base as? Player.ClipID).map { .clip($0) }
        }
    }
}
