//
//  SphericalLookPlayerTests.swift
//  Trimly360KitTests
//
//  A plain player that shows a raw file and never records: from the file to its
//  layout and asset options, and looking around in it.
//

import TrimlyMediaKitTestSupport
@_spi(Trimly360Kit) import TrimlyMediaKit
import AVFoundation
import Foundation
import Testing
@testable import Trimly360Kit

@Suite("Spherical look on a plain player")
struct SphericalLookPlayerTests {
    @Test("a GoPro file probes with no cache")
    func goProWithoutCache() throws {
        let request = SphericalProbeRequest(pathExtension: "360", videoTracks: [
            .init(id: 1, width: 4096, height: 1344), .init(id: 6, width: 4096, height: 1344),
        ])
        let layout = try request.inspect(reading: MediaDataSource(GoProStub.file())).layout
        guard case .goProEAC = layout else {
            Issue.record("expected a GoPro EAC layout, got \(String(describing: layout))")
            return
        }
    }

    @Test("a raw camera file opens as an MP4; anything else gets no override")
    func assetOptions() {
        for ext in ["insv", "OSV", "360"] {
            #expect(SphericalAssetProbe.assetOptions(pathExtension: ext)[AVURLAssetOverrideMIMETypeKey] as? String == "video/mp4")
        }
        #expect(SphericalAssetProbe.assetOptions(pathExtension: "mp4").isEmpty)
    }

    // MARK: - Looking around on a player that never records

    @Test("a drag while playing on a non-recording player is one point edit, committed on release")
    @MainActor
    func dragOnPreviewPlayer() {
        let player = PreviewLookPlayer()
        player.time = 4
        var commits: [(SphericalView, Double, SphericalViewTimeline<UUID>.Target)] = []
        let context = SphericalLookContext(
            player: player,
            commit: { view, time, target in commits.append((view, time, target)); return true },
            commitRecording: { _ in Issue.record("a preview never records"); return false },
            reset: {}
        )
        let session = SphericalLookSession()
        session.drag(dx: 0, dy: 0, viewportWidth: 1000, in: context)
        session.drag(dx: 100, dy: 0, viewportWidth: 1000, in: context)
        player.time = 6 // playback moves on under the finger
        session.drag(dx: 200, dy: 0, viewportWidth: 1000, in: context)
        session.end(.drag, committing: true, in: context)

        #expect(player.drafts.allSatisfy { $0.time == 4 && $0.target == .fileDefault })
        #expect(player.drafts.count == 2)
        #expect(commits.count == 1)
        #expect(commits.first?.1 == 4)
        #expect(commits.first?.0 == player.drafts.last?.view)
        #expect(player.endedDrafts == [true])
    }

    @Test("a double tap on a clip's path with motion does nothing but is counted, so the player can say why")
    @MainActor
    func ignoredResetIsCounted() throws {
        let moving = try #require(SphericalViewPath(keys: [
            .init(time: 0, view: SphericalView(yawDegrees: -30), easesToNext: true),
            .init(time: 4, view: SphericalView(yawDegrees: 60), easesToNext: false),
        ]))
        var resets = 0
        func context(for player: PreviewLookPlayer) -> SphericalLookContext {
            SphericalLookContext(
                player: player,
                commit: { _, _, _ in true }, commitRecording: { _ in true },
                reset: { resets += 1 }
            )
        }
        let session = SphericalLookSession()
        // Outside clips even a moving path resets; only a clip's recorded motion
        // is protected.
        let clipBox = LiveSphericalView<UUID>()
        clipBox.timeline = SphericalViewTimeline(entries: [.init(id: UUID(), start: 0, end: 10, path: moving)], defaultPath: .init(.front))
        let motion = PreviewLookPlayer(box: clipBox)
        session.reset(in: context(for: motion))
        #expect(resets == 0)
        #expect(session.ignoredResetCount == 1)

        let still = PreviewLookPlayer()
        session.reset(in: context(for: still))
        #expect(resets == 1)
        #expect(session.ignoredResetCount == 1, "a reset that ran is not an ignored one")
    }
}

/// A preview's player: one file-default view, never a recording.
@MainActor
private final class PreviewLookPlayer: SphericalLookPlayer {
    var time = 0.0
    var drafts: [(view: SphericalView, target: SphericalViewTimeline<UUID>.Target, time: Double)] = []
    var endedDrafts: [Bool] = []
    let box: LiveSphericalView<UUID>

    init(box: LiveSphericalView<UUID> = LiveSphericalView()) { self.box = box }

    var sphericalLookTime: Double { time }
    var sphericalLookRecords: Bool { false }
    var isRecordingSphericalView: Bool { false }
    func sphericalView(at seconds: Double) -> SphericalView { box.view(at: seconds) }
    func sphericalEditTarget(at seconds: Double) -> SphericalViewTimeline<UUID>.Target { box.editTarget(at: seconds) }
    func sphericalPath(for target: SphericalViewTimeline<UUID>.Target) -> SphericalViewPath { box.timeline.path(for: target) }
    func updateSphericalViewDraft(_ view: SphericalView, for target: SphericalViewTimeline<UUID>.Target, at seconds: Double) {
        drafts.append((view, target, seconds))
    }
    func endSphericalViewDraft(committing: Bool) { endedDrafts.append(committing) }
    func beginSphericalRecording(_ view: SphericalView, commit: @escaping (SphericalPathChanges<UUID>) -> Bool) {
        Issue.record("a preview never records")
    }
    func updateSphericalRecording(_ view: SphericalView) {}
    func endSphericalRecording(committing: Bool) {}
}
