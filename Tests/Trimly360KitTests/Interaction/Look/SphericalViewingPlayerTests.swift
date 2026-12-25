//
//  SphericalViewingPlayerTests.swift
//  Trimly360KitTests
//
//  What a player gets that brings only its four objects: how a drag, its end and a
//  reset reach the live view, and which of the two ways a paused frame is drawn again.
//

import AVFoundation
import Foundation
import Synchronization
import Testing
@testable import Trimly360Kit

@MainActor
private final class Viewer: SphericalViewingPlayer {
    let player = AVPlayer()
    let liveView = LiveSphericalView()
    let frames = SphericalPreviewFrames()
    var composition: AVVideoComposition?
    private(set) var changes: [SphericalView] = []

    func sphericalPictureChanged() { changes.append(liveView.view(at: 0)) }

    /// An item that has no composition yet, so that getting one can be seen.
    func load() {
        player.replaceCurrentItem(with: AVPlayerItem(asset: AVMutableComposition()))
        var configuration = AVVideoComposition.Configuration()
        configuration.frameDuration = CMTime(value: 1, timescale: 30)
        configuration.renderSize = CGSize(width: 16, height: 16)
        composition = AVVideoComposition(configuration: configuration)
    }

    var isComposedAgain: Bool { player.currentItem?.videoComposition != nil }
}

/// A preview surface that draws, and how often it was asked to.
private final class Surface: Sendable {
    let asked = Mutex(0)

    func attach(to frames: SphericalPreviewFrames) {
        frames.attachDisplay(owner: self) { [weak self] in self?.asked.withLock { $0 += 1 } }
        frames.isPresenting = true
    }
}

@Suite("A player that only shows a video")
@MainActor
struct SphericalViewingPlayerTests {
    @Test("without an item it has a time, a view and nothing to draw")
    func empty() {
        let viewer = Viewer()
        #expect(viewer.sphericalLookTime == 0 && viewer.sphericalView(at: 3) == .front)
        #expect(viewer.sphericalEditTarget(at: 0) == .fileDefault && viewer.sphericalPath(for: .fileDefault) == SphericalViewPath(.front))
        #expect(!viewer.sphericalLookRecords && !viewer.isRecordingSphericalView)
        viewer.redrawSphericalPicture()
        #expect(viewer.changes == [.front])
    }

    @Test("a drag turns the whole video, draws each new view once, and is kept")
    func drag() {
        let viewer = Viewer()
        viewer.load()
        viewer.updateSphericalViewDraft(.right, for: .fileDefault, at: 0)
        #expect(viewer.isComposedAgain && viewer.changes == [.right])
        viewer.updateSphericalViewDraft(.right, for: .fileDefault, at: 0)
        #expect(viewer.changes == [.right], "the same view is not drawn again")
        viewer.endSphericalViewDraft(committing: true)
        #expect(viewer.liveView.draft == nil && viewer.sphericalView(at: 9) == .right)
        #expect(viewer.changes == [.right], "what is kept is on screen already")
    }

    @Test("a refused drag goes back, and the end of no drag does nothing")
    func refused() {
        let viewer = Viewer()
        viewer.endSphericalViewDraft(committing: false)
        #expect(viewer.changes.isEmpty)
        viewer.updateSphericalViewDraft(.back, for: .fileDefault, at: 0)
        viewer.endSphericalViewDraft(committing: false)
        #expect(viewer.liveView.draft == nil && viewer.changes == [.back, .front])
    }

    @Test("a gesture through its context: dragged, kept, and reset by a double tap")
    func gesture() {
        let viewer = Viewer()
        let session = SphericalLookSession(), context = viewer.sphericalLookContext
        session.drag(dx: 0, dy: 0, viewportWidth: 1000, in: context)
        session.drag(dx: 100, dy: 0, viewportWidth: 1000, in: context)
        session.end(.drag, committing: true, in: context)
        let turned = viewer.sphericalView(at: 0)
        #expect(turned != .front && viewer.changes == [turned] && viewer.liveView.draft == nil)
        session.reset(in: context)
        #expect(viewer.sphericalView(at: 0) == .front && viewer.changes == [turned, .front])
        #expect((context.host as? SphericalLookPlayerHost<Viewer>)?.commitRecording([:]) == false)
    }

    @Test("a frame the preview has is drawn by the preview, not composed again")
    func presenting() {
        let viewer = Viewer(), surface = Surface()
        viewer.load()
        surface.attach(to: viewer.frames)
        let before = surface.asked.withLock { $0 }
        viewer.liveView.motion = nil
        viewer.redrawSphericalPicture()
        #expect(surface.asked.withLock { $0 } == before + 1 && !viewer.isComposedAgain)
    }

    @Test("the preview taking over or giving back redraws, and does not keep the player", .timeLimit(.minutes(1)))
    func modes() async throws {
        var viewer: Viewer? = Viewer()
        let frames = try #require(viewer?.frames)
        viewer?.load()
        viewer?.observeSphericalPreviewMode()
        let surface = Surface()
        surface.attach(to: frames)
        while viewer?.changes.isEmpty == true { await Task.yield() }
        #expect(viewer?.changes == [.front])
        weak let gone = viewer
        viewer = nil
        #expect(gone == nil)
        frames.detachDisplay(owner: surface)
    }
}
