//
//  InteractionAPITests.swift
//  PublicAPITests
//
//  A preview that draws itself, the gestures that turn it, and a picture that
//  surrounds the viewer, with a plain `import`.
//

import AVFoundation
import Foundation
import SwiftUI
import Synchronization
import Testing
import Trimly360Kit

#if !os(tvOS)
/// What an app writes around its player.
@MainActor
private final class Preview: SphericalNonRecordingLookPlayer {
    let player = AVPlayer()
    let frames = SphericalPreviewFrames()
    let liveView = LiveSphericalView<Int>()
    let presenter = SphericalPreviewPresenter()

    func show(_ asset: AVAsset, layout: SphericalLayout) async throws {
        let playable = try await SphericalComposition.playableAsset(from: asset, layout: layout)
        let item = AVPlayerItem(asset: playable)
        item.videoComposition = try await SphericalComposition.videoComposition(
            for: playable, layout: layout, liveView: liveView, previewFrames: frames,
            renderSize: SphericalComposition.previewRenderSize, configuration: SphericalRenderConfiguration.sourceColor
        )
        item.add(SphericalPreviewOutput.make())
        player.replaceCurrentItem(with: item)
        presenter.attach(player: player, source: .init(frames: frames, liveView: liveView)) { _, _ in nil }
        presenter.pixelWidth = 640
    }

    // A player that never records: no recording members.
    var sphericalLookTime: Double { player.currentItem == nil ? 0 : player.currentTime().seconds }
    func sphericalView(at seconds: Double) -> SphericalView { liveView.view(at: seconds) }
    func sphericalEditTarget(at seconds: Double) -> SphericalViewTimeline<Int>.Target { liveView.editTarget(at: seconds) }
    func sphericalPath(for target: SphericalViewTimeline<Int>.Target) -> SphericalViewPath { liveView.timeline.path(for: target) }
    func updateSphericalViewDraft(_ view: SphericalView, for target: SphericalViewTimeline<Int>.Target, at seconds: Double) {
        liveView.draft = .point(view, on: target, at: seconds)
        if frames.isPresenting { frames.noteViewChanged() }
    }
    func endSphericalViewDraft(committing: Bool) {
        if committing { liveView.commitDraft() } else { liveView.draft = nil }
        frames.noteViewChanged()
    }
}

/// A player that records and draws no preview, as the documentation of
/// `SphericalLookPlayer` describes it.
@MainActor
private final class Recorder: SphericalLookPlayer {
    let liveView = LiveSphericalView<Int>()
    var seconds = 0.0
    var commit: ((SphericalPathChanges<Int>) -> Bool)?

    var sphericalLookTime: Double { seconds }
    var sphericalLookRecords: Bool { true }
    var isRecordingSphericalView: Bool { liveView.isRecording }
    func sphericalView(at seconds: Double) -> SphericalView { liveView.view(at: seconds) }
    func sphericalEditTarget(at seconds: Double) -> SphericalViewTimeline<Int>.Target { liveView.editTarget(at: seconds) }
    func sphericalPath(for target: SphericalViewTimeline<Int>.Target) -> SphericalViewPath { liveView.timeline.path(for: target) }
    func updateSphericalViewDraft(_ view: SphericalView, for target: SphericalViewTimeline<Int>.Target, at seconds: Double) {}
    func endSphericalViewDraft(committing: Bool) {}
    func beginSphericalRecording(_ view: SphericalView, commit: @escaping (SphericalPathChanges<Int>) -> Bool) {
        self.commit = commit
        updateSphericalRecording(view)
    }
    func updateSphericalRecording(_ view: SphericalView) {
        liveView.draft = .recording(view)
        liveView.recordShown(view, at: seconds)
    }
    func endSphericalRecording(committing: Bool) {
        guard let recording = liveView.finishRecording(committing: committing), committing else { return }
        let changes = recording.after.changedPaths(since: recording.before)
        if !changes.isEmpty, commit?(changes) != true { liveView.timeline = recording.before }
    }
}

/// Says it does not record, and then answers that it does.
@MainActor
private final class Contradiction: SphericalNonRecordingLookPlayer {
    var sphericalLookTime: Double { 0 }
    var sphericalLookRecords: Bool { true }
    func sphericalView(at seconds: Double) -> SphericalView { .front }
    func sphericalEditTarget(at seconds: Double) -> SphericalViewTimeline<Int>.Target { .fileDefault }
    func sphericalPath(for target: SphericalViewTimeline<Int>.Target) -> SphericalViewPath { .init(.front) }
    func updateSphericalViewDraft(_ view: SphericalView, for target: SphericalViewTimeline<Int>.Target, at seconds: Double) {}
    func endSphericalViewDraft(committing: Bool) {}
}

struct InteractionAPITests {
    @Test(.enabled(if: canStitch, "This machine has no GPU that runs the stitch kernels."), .timeLimit(.minutes(1)))
    @MainActor
    func aPreviewThatDrawsItself() async throws {
        let video = PaintedVideo.fisheyes
        let layout = try video.layout()
        try await video.withAsset { @MainActor asset in
            let preview = Preview()
            let changes = Mutex(0)
            preview.frames.setModeObserver { changes.withLock { $0 += 1 } }
            try await preview.show(asset, layout: layout)
            #expect(preview.presenter.isAttached && changes.withLock { $0 } == 1)
            while !preview.frames.isPresenting {
                _ = preview.presenter.refresh(at: CACurrentMediaTime())
                try await Task.sleep(for: .milliseconds(10))
            }
            #expect(preview.frames.latestStitchSeconds == nil && !preview.frames.halvesLargeFisheyes)
            preview.frames.halvesLargeFisheyes = true
            #expect(preview.frames.halvesLargeFisheyes)
            #expect(preview.presenter.layer.superlayer == nil)

            #if os(iOS) || os(visionOS)
            preview.presenter.foregroundRecoveryNeedsRefresh = { false }
            preview.presenter.suspendForBackground()
            preview.presenter.resumeAfterForeground()
            #expect(!preview.presenter.hasLivePicture(on: AVPlayerLayer(player: nil)))
            _ = preview.presenter.foregroundSnapshotBuffer()
            #endif
            preview.frames.isSuspended = true
            #expect(!preview.frames.isPresenting)
            preview.presenter.detach()
            preview.frames.setModeObserver(nil)
            preview.frames.removeAll()
            #expect(!preview.presenter.isAttached)
        }
    }

    @MainActor
    @Test func turningThePicture() {
        let preview = Preview()
        let session = SphericalLookSession()
        var stored: [SphericalView] = []
        let context = SphericalLookContext(
            player: preview,
            commit: { view, _, target in stored.append(view); return target == .fileDefault },
            commitRecording: { _ in false },
            reset: {}
        )
        let anyPlayer: any SphericalLookPlayer<Int> = preview
        _ = SphericalLookContext(player: anyPlayer, commit: { $2 == .clip(1) }, commitRecording: { $0.isEmpty }, reset: {})
        session.pointerMoved(dx: 0, dy: 0, viewportWidth: 1000, in: context)
        session.pointerMoved(dx: 100, dy: 0, viewportWidth: 1000, in: context)
        #expect(session.liveView != nil && session.liveView == preview.liveView.view(at: 0))
        session.pointerZoomed(by: 1.5, viewportWidth: 1000, in: context)
        session.pointerEnded(committing: true, in: context)
        #expect(stored.count == 1 && session.liveView == nil)
        #expect(stored.first == preview.liveView.view(at: 0) && stored.first != .front)
        session.cancel(in: context)
        #expect(session.ignoredResetCount == 0 && session.clipEditCount == 0)

        _ = Color.black.sphericalLookGestures(enabled: true, session: session, context: context)
        _ = Color.black.sphericalLookGestures(enabled: true, session: session, context: context, cropWidth: 0.5) { _ in }
        #expect(SphericalView.front.turned(yaw: 15, pitch: -5) == SphericalView(yawDegrees: 15, pitchDegrees: -5))
    }

    @MainActor
    @Test(arguments: [true, false])
    func aDragWhilePlayingIsRecorded(accepted: Bool) throws {
        let recorder = Recorder()
        var kept: [SphericalPathChanges<Int>] = []
        let context = SphericalLookContext(
            player: recorder,
            commit: { _, _, _ in Issue.record("playing never point-edits"); return false },
            commitRecording: { kept.append($0); return accepted },
            reset: {}
        )
        let session = SphericalLookSession()
        for step in 0...4 {
            recorder.seconds = Double(step)
            session.pointerMoved(dx: Double(step) * 100, dy: 0, viewportWidth: 1000, in: context)
        }
        session.pointerEnded(committing: true, in: context)
        let path = try #require(kept.first?[.fileDefault])
        #expect(kept.count == 1 && !path.isConstant && !recorder.liveView.isRecording)
        #expect(recorder.liveView.timeline.path(for: .fileDefault) == (accepted ? path : SphericalViewPath(.front)))
    }

    #if os(macOS)
    @Test func aPlayerThatContradictsItselfIsStopped() async {
        await #expect(processExitsWith: .failure) {
            await MainActor.run { Contradiction().beginSphericalRecording(.front) { _ in false } }
        }
    }
    #endif

    @MainActor
    @Test func aPictureAllAround() {
        let picture = SphericalImmersivePicture()
        let player = AVPlayer()
        picture.attach(player: player, source: .init(frames: SphericalPreviewFrames(), liveView: LiveSphericalView()))
        #expect(picture.isAttached && picture.isAttached(to: player) && !picture.isAttached(to: AVPlayer()))
        picture.refresh(at: CACurrentMediaTime())
        #expect(picture.renderer.status != .failed)
        picture.detach()
        #expect(!picture.isAttached)
    }

    @Test func standingInAPicture() {
        let mesh = SphericalImmersiveMesh()
        #expect(mesh.positions.count == mesh.textureCoordinates.count && mesh.indices.count.isMultiple(of: 3))
        let look = SphericalImmersiveLook(facing: SphericalView(yawDegrees: 90))
        #expect(look.isAtRest && !look.canZoomOut && look.magnification == 1 && look.eye == Vec3(0, 0, 0))
        let near = look.zoomed(by: SphericalImmersiveLook.zoomStep, toward: Vec3(0, 0, -1))
        #expect(near.canZoomOut && abs(near.magnification - 1.5) < 1e-9 && near.eye.z < 0)
        #expect(near.turned(from: Vec3(0, 0, -1), to: Vec3(1, 0, 0)).yaw != look.yaw)
        #expect(near.reset() == look)
    }

    @Test func controlsBeforeTheViewer() {
        typealias Placement = SphericalImmersiveControlsPlacement
        let head = Placement.Head(position: Vec3(0, 1.6, 0), ahead: Vec3(0, 0, -1), right: Vec3(1, 0, 0))
        #expect(head.seen(from: head).ahead.z < -0.999 && head.right == Vec3(1, 0, 0))
        var placement = Placement(before: head)
        #expect(!placement.isMoving && placement.position.z < -1 && placement.position.y < head.position.y)
        #expect(placement.orientation.vector.w > 0.9)
        placement.follow(.init(position: head.position, ahead: Vec3(1, 0, 0), right: Vec3(0, 0, 1)), seconds: 1.0 / 90)
        #expect(placement.isMoving)
    }
}
#endif
