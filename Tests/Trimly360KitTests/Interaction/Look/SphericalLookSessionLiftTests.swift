//
//  SphericalLookSessionLiftTests.swift
//  Trimly360KitTests
//
//  What the look surface relies on when the system takes a drag away: the surface
//  ends an input both from `.onEnded` and from its `@GestureState` reset, in an
//  order SwiftUI does not specify. Ending twice must commit once, and a drag that
//  was never ended must not be what the next drag continues.
//

import Foundation
import Testing
@testable import Trimly360Kit

@MainActor
@Suite("Spherical look session lift")
struct SphericalLookSessionLiftTests {

    private let firstClip = UUID()
    private let secondClip = UUID()

    private func makePlayer() -> LiftPlayer {
        LiftPlayer(timeline: SphericalViewTimeline(
            entries: [
                .init(id: firstClip, start: 0, end: 10, path: .init(.front)),
                .init(id: secondClip, start: 40, end: 50, path: .init(.back)),
            ],
            defaultPath: .init(.front)
        ))
    }

    private func context(_ player: LiftPlayer, commits: Box) -> SphericalLookContext {
        SphericalLookContext(
            player: player,
            commit: { view, time, target in
                commits.value.append((view, time, target))
                return true
            },
            commitRecording: { _ in true },
            reset: {}
        )
    }

    @Test("an input ended by both its lift and its gesture-state reset commits once")
    func endedTwiceCommitsOnce() {
        let player = makePlayer()
        let commits = Box()
        let context = context(player, commits: commits)
        let look = SphericalLookSession()

        player.time = 3
        look.drag(dx: 60, dy: 0, viewportWidth: 400, in: context)
        look.end(.drag, committing: true, in: context)
        look.end(.drag, committing: true, in: context)
        #expect(commits.value.count == 1)
        #expect(commits.value.first?.2 == .clip(firstClip))
        #expect(player.draftsEnded == 1)
    }

    @Test("a drag after an ended one starts where the player is now, on the clip there")
    func nextDragStartsFresh() throws {
        let player = makePlayer()
        let commits = Box()
        let context = context(player, commits: commits)
        let look = SphericalLookSession()

        player.time = 3
        look.drag(dx: 60, dy: 0, viewportWidth: 400, in: context)
        // The system took the drag: only the gesture-state reset arrives.
        look.end(.drag, committing: true, in: context)

        player.time = 45
        look.drag(dx: 60, dy: 0, viewportWidth: 400, in: context)
        look.end(.drag, committing: true, in: context)

        #expect(commits.value.count == 2)
        let second = try #require(commits.value.last)
        #expect(second.2 == .clip(secondClip), "the later drag edits the clip under the playhead now")
        #expect(second.1 == 45)
        #expect(abs(second.0.yawDegrees - SphericalView.back.yawDegrees) > 1, "it starts from the back view and turns")
    }

    @Test("a drag left open is what the next touch continues: the reason the surface must end it")
    func openDragCarriesOver() throws {
        let player = makePlayer()
        let commits = Box()
        let context = context(player, commits: commits)
        let look = SphericalLookSession()

        player.time = 3
        look.drag(dx: 60, dy: 0, viewportWidth: 400, in: context)
        player.time = 45
        look.drag(dx: 60, dy: 0, viewportWidth: 400, in: context)
        look.end(.drag, committing: true, in: context)

        let only = try #require(commits.value.first)
        #expect(commits.value.count == 1)
        #expect(only.2 == .clip(firstClip))
        #expect(only.1 == 3)
    }

    /// A session is state of a view, and may outlive the player it was used with.
    @Test("a gesture handed to a player with other ids in the middle edits none of its clips")
    func otherIDs() {
        let player = makePlayer()
        let commits = Box()
        let look = SphericalLookSession()
        player.time = 3
        look.drag(dx: 60, dy: 0, viewportWidth: 400, in: context(player, commits: commits))

        final class Numbered: SphericalNonRecordingLookPlayer {
            let timeline = SphericalViewTimeline(entries: [.init(id: 1, start: 0, end: 10, path: nil)], defaultPath: .init(.front))
            var drafts = 0, ended: [Bool] = []
            var sphericalLookTime: Double { 3 }
            func sphericalView(at seconds: Double) -> SphericalView { timeline.resolve(at: seconds) }
            func sphericalEditTarget(at seconds: Double) -> SphericalViewTimeline<Int>.Target { timeline.editTarget(at: seconds) }
            func sphericalPath(for target: SphericalViewTimeline<Int>.Target) -> SphericalViewPath { timeline.path(for: target) }
            func updateSphericalViewDraft(_ view: SphericalView, for target: SphericalViewTimeline<Int>.Target, at seconds: Double) { drafts += 1 }
            func endSphericalViewDraft(committing: Bool) { ended.append(committing) }
        }
        let other = Numbered()
        var stored: [SphericalViewTimeline<Int>.Target] = []
        let context = SphericalLookContext(
            player: other, commit: { _, _, target in stored.append(target); return true }, commitRecording: { _ in false }, reset: {}
        )
        look.drag(dx: 90, dy: 0, viewportWidth: 400, in: context)
        look.end(.drag, committing: true, in: context)
        #expect(other.drafts == 0 && other.ended == [false] && stored.isEmpty && commits.value.isEmpty)
        look.drag(dx: 90, dy: 0, viewportWidth: 400, in: context)
        look.end(.drag, committing: true, in: context)
        #expect(other.drafts == 1 && other.ended == [false, true] && stored == [.clip(1)])
    }

    @Test("the remote's turn and zoom are one look, committed once when it lets go, stopped at the zoom limit")
    func remotePointerTurnsAndZooms() throws {
        let player = makePlayer()
        let commits = Box()
        let context = context(player, commits: commits)
        let look = SphericalLookSession()

        player.time = 3
        look.pointerMoved(dx: -100, dy: 0, viewportWidth: 1920, in: context)
        look.pointerZoomed(by: 2, viewportWidth: 1920, in: context)
        // Far past the closest zoom: what is left is dropped, so zooming back starts at once.
        look.pointerZoomed(by: 100, viewportWidth: 1920, in: context)
        look.pointerZoomed(by: 0.5, viewportWidth: 1920, in: context)
        look.pointerEnded(committing: true, in: context)
        look.pointerEnded(committing: true, in: context)

        let only = try #require(commits.value.first)
        #expect(commits.value.count == 1)
        #expect(player.draftsEnded == 1)
        #expect(only.0.yawDegrees > 0, "the turn is kept")
        #expect(abs(only.0.fovDegrees - SphericalView.fovRange.lowerBound * 2) < 1e-9)
    }
}

@MainActor
private final class Box {
    var value: [(SphericalView, Double, SphericalViewTimeline<UUID>.Target)] = []
}

/// A paused player over a fixed timeline.
@MainActor
private final class LiftPlayer: SphericalLookPlayer {
    let timeline: SphericalViewTimeline<UUID>
    var time = 0.0
    private(set) var draftsEnded = 0

    init(timeline: SphericalViewTimeline<UUID>) { self.timeline = timeline }

    var sphericalLookTime: Double { time }
    var sphericalLookRecords: Bool { false }
    var isRecordingSphericalView: Bool { false }
    func sphericalView(at seconds: Double) -> SphericalView { timeline.resolve(at: seconds) }
    func sphericalEditTarget(at seconds: Double) -> SphericalViewTimeline<UUID>.Target { timeline.editTarget(at: seconds) }
    func sphericalPath(for target: SphericalViewTimeline<UUID>.Target) -> SphericalViewPath { timeline.path(for: target) }
    func updateSphericalViewDraft(_ view: SphericalView, for target: SphericalViewTimeline<UUID>.Target, at seconds: Double) {}
    func endSphericalViewDraft(committing: Bool) { draftsEnded += 1 }
    func beginSphericalRecording(_ view: SphericalView, commit: @escaping (SphericalPathChanges<UUID>) -> Bool) {}
    func updateSphericalRecording(_ view: SphericalView) {}
    func endSphericalRecording(committing: Bool) {}
}
