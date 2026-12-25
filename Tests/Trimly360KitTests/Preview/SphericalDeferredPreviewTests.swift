//
//  SphericalDeferredPreviewTests.swift
//  Trimly360KitTests
//
//  The 360° preview applies the view when a frame is shown, not when it is
//  composed (`SphericalPreviewFrames`): while a surface draws, the compositor
//  keeps each request's lens frames and answers with a placeholder, and the
//  frame drawn from them carries the view of the moment it is drawn — which
//  is what makes a drag follow the finger instead of trailing it by AVPlayer's
//  look-ahead. With no surface the compositor stitches.
//

import AVFoundation
import CoreVideo
import Foundation
import QuartzCore
import Testing
@testable import Trimly360Kit

@Suite("Spherical deferred preview")
@MainActor
struct SphericalDeferredPreviewTests {
    private static let side = 256
    private static let renderSize = CGSize(width: 192, height: 108)

    /// Stands in for the surface that draws.
    private let surface = NSObject()
    private let composedView = SphericalView()
    private let draggedView = SphericalView(yawDegrees: 150, pitchDegrees: -20, fovDegrees: 75)

    private func reference(_ textures: [RGBATexture], _ calibration: LensCalibration, view: SphericalView) -> [UInt8] {
        ReferenceStitcher.stitch(
            textures, layout: .dualFisheye(.twoTracks(lens0: 1, lens1: 2), calibration),
            width: Int(Self.renderSize.width), height: Int(Self.renderSize.height),
            directions: .viewport(view)
        )
    }

    private func meanDifference(_ a: [UInt8], _ b: [UInt8]) -> Double {
        var sum = 0.0
        for at in stride(from: 0, to: min(a.count, b.count), by: 4) {
            for c in 0..<3 { sum += abs(Double(a[at + c]) - Double(b[at + c])) }
        }
        return sum / Double(max(1, min(a.count, b.count) / 4 * 3))
    }

    private struct Stitch {
        let url: URL
        let textures: [RGBATexture]
        let calibration: LensCalibration
        let playable: AVAsset
        let composition: AVVideoComposition
    }

    /// A two-lens pattern movie and its preview composition, reading
    /// `liveView` and leaving lens frames in `frames`.
    private func stitch(frameCount: Int = 3, liveView: any SphericalViewSource, frames: SphericalPreviewFrames) async throws -> Stitch {
        let (calibration, textures) = try await PatternFrames.leveledX3LensPair()
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("spherical-deferred-\(UUID().uuidString).mov")
        try await SphericalPatternMovie.write(textures, frameCounts: [frameCount, frameCount], to: url)
        let asset = SphericalPatternMovie.asset(at: url)
        let ids = try await asset.loadTracks(withMediaType: .video).map(\.trackID)
        try #require(ids.count == 2)
        let layout = SphericalLayout.dualFisheye(.twoTracks(lens0: ids[0], lens1: ids[1]), calibration)
        let playable = try await SphericalComposition.playableAsset(from: asset, layout: layout)
        let composition = try await SphericalComposition.videoComposition(
            for: playable, layout: layout, liveView: liveView,
            previewFrames: frames, renderSize: Self.renderSize,
            configuration: SphericalRenderConfiguration.sourceColor
        )
        return Stitch(url: url, textures: textures, calibration: calibration, playable: playable, composition: composition)
    }

    private func drawn(_ frame: SphericalLensFrames, view: SphericalView) throws -> [UInt8] {
        var buffer: CVPixelBuffer?
        let attributes = SphericalFrameRecipe.bufferAttributes(
            width: Int(Self.renderSize.width), height: Int(Self.renderSize.height), deep: frame.recipe.rendersDeep
        )
        CVPixelBufferCreate(
            nil, Int(Self.renderSize.width), Int(Self.renderSize.height),
            kCVPixelFormatType_32BGRA, attributes as CFDictionary, &buffer
        )
        let output = try #require(buffer)
        try SphericalPreviewRenderer.draw(frame, view: view, into: output)
        return SphericalPatternMovie.rgba(output)
    }

    @Test("with a surface drawing, a composed frame's lens frames wait and are drawn through the view of that moment", .stitchesOnGPU)
    func viewIsAppliedAtDisplay() async throws {
        let box = LiveSphericalView(composedView)
        // A stopped clock: the stand-in surface never refreshes, and this is
        // not about the liveness guard (`SphericalPreviewLivenessTests`).
        let frames = SphericalPreviewFrames(now: { 0 })
        frames.attachDisplay(owner: surface, onActivity: {})
        let stitch = try await stitch(liveView: box, frames: frames)
        defer { try? FileManager.default.removeItem(at: stitch.url) }

        // The player's look-ahead: every frame is composed before any is shown.
        _ = try await SphericalPatternMovie.readFrames(stitch.playable, composition: stitch.composition)
        // The finger moves after the frames were composed
        box.draft = .point(draggedView, on: .fileDefault, at: 0)

        let shown = try #require(frames.take(at: 1.0 / 30, rate: 1), "the compositor kept no lens frames for the surface")
        let picture = try drawn(shown.frame, view: box.view(at: shown.frame.seconds))
        let dragged = reference(stitch.textures, stitch.calibration, view: draggedView)
        let composed = reference(stitch.textures, stitch.calibration, view: composedView)
        #expect(meanDifference(picture, dragged) < 4, "the frame shows where the finger is now")
        #expect(meanDifference(picture, composed) > 10, "not where it was when the frame was composed")
        // The frame after it is still waiting
        #expect(frames.take(at: 2.0 / 30, rate: 1) != nil)
    }

    @Test("with no surface, or the picture lent to another layer, the compositor stitches", .stitchesOnGPU)
    func undeferredFramesAreStitched() async throws {
        for lent in [false, true] {
            let box = LiveSphericalView(draggedView)
            let frames = SphericalPreviewFrames()
            if lent {
                frames.attachDisplay(owner: surface, onActivity: {})
                frames.isSuspended = true
            }
            #expect(!frames.defersToDisplay)
            let stitch = try await stitch(liveView: box, frames: frames)
            defer { try? FileManager.default.removeItem(at: stitch.url) }
            let composed = try await SphericalPatternMovie.readFrames(stitch.playable, composition: stitch.composition)
            let first = try #require(composed.first)
            #expect(meanDifference(first, reference(stitch.textures, stitch.calibration, view: draggedView)) < 4)
            #expect(!frames.holdsFrames)
        }
    }

    @Test("a surface coming or going flips the mode, tells the observer once, and leaves nothing behind", .stitchesOnGPU)
    func modeChanges() async throws {
        let frames = SphericalPreviewFrames(now: { 0 }) // no surface refreshes here
        let flips = Counter()
        frames.setModeObserver { flips.increment() }
        frames.attachDisplay(owner: surface, onActivity: {})
        #expect(frames.defersToDisplay)
        frames.attachDisplay(owner: surface, onActivity: {})
        #expect(flips.value == 1, "attaching again is not a change")

        let box = LiveSphericalView(composedView)
        let stitch = try await stitch(liveView: box, frames: frames)
        defer { try? FileManager.default.removeItem(at: stitch.url) }
        _ = try await SphericalPatternMovie.readFrames(stitch.playable, composition: stitch.composition)
        #expect(frames.holdsFrames)

        frames.isSuspended = true
        #expect(!frames.defersToDisplay)
        #expect(!frames.holdsFrames, "the lens frames kept for the surface are released")
        #expect(flips.value == 2)
        frames.detachDisplay(owner: surface)
        #expect(flips.value == 2, "already not deferring")
        frames.isSuspended = false
        #expect(!frames.defersToDisplay)
        #expect(flips.value == 2)
    }

    @Test("the view changing wakes the surface")
    func viewChangeWakesTheSurface() {
        let frames = SphericalPreviewFrames()
        let wakes = Counter()
        frames.noteViewChanged()
        frames.attachDisplay(owner: surface, onActivity: { wakes.increment() })
        frames.noteViewChanged()
        #expect(wakes.value == 1)
        frames.detachDisplay(owner: surface)
        frames.noteViewChanged()
        #expect(wakes.value == 1)
    }

    @Test("a surface that goes away without detaching stops the deferral with it")
    func surfaceDeallocated() {
        let frames = SphericalPreviewFrames()
        var owner: NSObject? = NSObject()
        frames.attachDisplay(owner: owner!, onActivity: {})
        #expect(frames.defersToDisplay)
        owner = nil
        #expect(!frames.defersToDisplay)
    }

    @Test("the draw size follows the surface, inside the size the player composes at")
    func renderSize() {
        let full = SphericalComposition.previewRenderSize
        #expect(SphericalPreviewRenderer.renderSize(forPixelWidth: 5000) == (Int(full.width), Int(full.height)))
        #expect(SphericalPreviewRenderer.renderSize(forPixelWidth: 1179) == (1280, 720))
        #expect(SphericalPreviewRenderer.renderSize(forPixelWidth: 1280) == (1280, 720))
        #expect(SphericalPreviewRenderer.renderSize(forPixelWidth: 200) == (640, 360))
        #expect(SphericalPreviewRenderer.renderSize(forPixelWidth: 0) == (Int(full.width), Int(full.height)))
        #expect(SphericalPreviewRenderer.renderSize(forPixelWidth: .nan) == (Int(full.width), Int(full.height)))
        for width in stride(from: 100.0, through: 2400, by: 37) {
            let size = SphericalPreviewRenderer.renderSize(forPixelWidth: width)
            #expect(size.height % 2 == 0 && size.width % 2 == 0)
            #expect(abs(Double(size.width) / Double(size.height) - Double(full.width / full.height)) < 0.01)
        }
    }

    /// The facts the surface is built on, checked on a real `AVPlayer`:
    /// - a request answered with the compositor's one placeholder buffer plays
    ///   like any other frame, and the item's video output hands that buffer
    ///   back with its mark, at the request's composition time;
    /// - the preview keeps independent copies, releasing decoder surfaces;
    /// - retained lens frames match the placeholder's presentation time;
    ///   a short miss is permitted by the bounded queue.
    @Test("a playing AVPlayer returns marked placeholders with matching lens frames", .stitchesOnGPU)
    func playerShowsPlaceholdersWithWaitingLensFrames() async throws {
        let box = LiveSphericalView(composedView)
        // A stopped clock: this loop stands in for the display link but runs
        // only when the main actor gets to it. Held up for half a second, the
        // liveness guard rightly hands frames back to the compositor, which is
        // `SphericalPreviewLivenessTests`' subject, not this one's.
        let frames = SphericalPreviewFrames(now: { 0 })
        frames.attachDisplay(owner: surface, onActivity: {})
        let stitch = try await stitch(frameCount: 60, liveView: box, frames: frames)
        defer { try? FileManager.default.removeItem(at: stitch.url) }

        let item = AVPlayerItem(asset: stitch.playable)
        item.videoComposition = stitch.composition
        let output = SphericalPreviewOutput.make()
        item.add(output)
        let player = AVPlayer(playerItem: item)
        player.isMuted = true
        player.play()

        var shownTimes: [Double] = []
        var placeholders = 0
        var hits = 0
        var lastFrame: SphericalLensFrames?
        // One play-through yields only as many samples as this loop gets turns,
        // a handful on a loaded machine: play again until there are enough.
        let deadline = ContinuousClock.now + .seconds(60)
        while ContinuousClock.now < deadline {
            let time = output.itemTime(forHostTime: CACurrentMediaTime())
            if output.hasNewPixelBuffer(forItemTime: time) {
                var display = CMTime.invalid
                if let buffer = output.copyPixelBuffer(forItemTime: time, itemTimeForDisplay: &display) {
                    shownTimes.append(display.seconds)
                    if SphericalPreviewFrames.isPlaceholder(buffer) { placeholders += 1 }
                    let rate = Double(player.rate)
                    if let taken = frames.take(at: display.seconds, rate: rate) {
                        #expect(abs(taken.frame.seconds - display.seconds) <= SphericalFrameQueue<SphericalLensFrames>.matchTolerance)
                        hits += 1
                        lastFrame = taken.frame
                    } else if frames.isPlaceholder(buffer) {
                        frames.noteMissingLensFrames(rate: rate)
                    }
                }
            }
            if item.status == .failed { break }
            if player.currentTime().seconds >= 1.9 {
                if hits >= 10 { break }
                await player.seek(to: .zero, toleranceBefore: .zero, toleranceAfter: .zero)
                player.play()
            }
            try await Task.sleep(for: .milliseconds(4))
        }
        player.pause()
        print("deferred preview through AVPlayer: shown=\(shownTimes.count) placeholders=\(placeholders) "
            + "lensFrames=\(hits) reached=\(player.currentTime().seconds) status=\(item.status.rawValue) "
            + "error=\(String(describing: item.error))")

        #expect(item.status != .failed)
        #expect(placeholders == shownTimes.count, "the output hands the compositor's placeholder back, mark included")
        #expect(hits >= 10, "playback draws from the lens queue throughout the run")
        #expect(frames.defersToDisplay, "playback sustained display-time stitching")
        // And they draw: the last one, through a view set long after it was composed.
        let frame = try #require(lastFrame)
        let picture = try drawn(frame, view: draggedView)
        #expect(meanDifference(picture, reference(stitch.textures, stitch.calibration, view: draggedView)) < 4)
    }

    #if !os(tvOS)
    /// The player surface's own loop, off screen: refreshes driven by hand
    /// instead of a display link.
    @Test("the surface draws the frame the player shows, redraws it when the view turns, and steps aside when it detaches", .stitchesOnGPU)
    func presenterDrawsAndRedraws() async throws {
        let box = LiveSphericalView(composedView)
        let frames = SphericalPreviewFrames()
        let presenter = SphericalPreviewPresenter()
        presenter.pixelWidth = 640
        let stitch = try await stitch(frameCount: 60, liveView: box, frames: frames)
        defer { try? FileManager.default.removeItem(at: stitch.url) }
        let item = AVPlayerItem(asset: stitch.playable)
        item.videoComposition = stitch.composition
        item.add(SphericalPreviewOutput.make())
        let player = AVPlayer(playerItem: item)
        player.isMuted = true

        #expect(presenter.layer.isHidden, "nothing of its own to show yet")
        presenter.attach(player: player, source: SphericalPreviewSource(frames: frames, liveView: box)) { _, _ in nil }
        #expect(frames.defersToDisplay)
        player.play()

        func refreshUntil(timeout: Duration = .seconds(60), _ condition: () -> Bool) async throws -> Bool {
            let deadline = ContinuousClock.now + timeout
            while true {
                presenter.refresh(at: CACurrentMediaTime() + 1.0 / 60)
                if condition() { return true }
                if ContinuousClock.now >= deadline { return false }
                try await Task.sleep(for: .milliseconds(4))
            }
        }

        // Playing: the layer comes up with the frames it drew
        #expect(try await refreshUntil { !presenter.layer.isHidden && presenter.drawnFrames >= 3 })
        #expect(frames.isPresenting)
        #expect(presenter.layer.sampleBufferRenderer.status != .failed)

        // Paused: a turned view is one more picture, with nothing recomposed
        player.pause()
        #expect(try await refreshUntil { !presenter.refresh(at: CACurrentMediaTime()) })
        let settled = presenter.drawnFrames
        box.draft = .point(draggedView, on: .fileDefault, at: 0)
        frames.noteViewChanged()
        #expect(try await refreshUntil { presenter.drawnFrames > settled })
        #expect(!presenter.layer.isHidden)

        // iOS can purge the display layer's image while the paused player
        // still holds the same frame. Recovery must submit that frame again.
        try #require(try await refreshUntil { !presenter.refresh(at: CACurrentMediaTime()) })
        let beforeForeground = presenter.drawnFrames
        presenter.suspendForBackground()
        #expect(!presenter.refresh(at: CACurrentMediaTime()))
        presenter.resumeAfterForeground()
        #expect(try await refreshUntil(timeout: .seconds(3)) { presenter.drawnFrames > beforeForeground })

        // Detached: the compositor stitches again, and this layer is out of the way
        presenter.detach()
        #expect(presenter.layer.isHidden)
        #expect(!frames.defersToDisplay)
        #expect(!frames.isPresenting)
    }

    /// Looks somewhere, out of range, and is no `LiveSphericalView`.
    private struct OwnView: SphericalViewSource {
        var motion: SphericalMotionCorrection? { nil }
        func view(at seconds: Double) -> SphericalView { SphericalView(yawDegrees: 400, fovDegrees: .nan) }
    }

    @Test("a view of the caller's own is drawn, normalized, and records nothing", .stitchesOnGPU, .timeLimit(.minutes(1)))
    func ownView() async throws {
        let frames = SphericalPreviewFrames()
        let renderer = ControlledPreviewRenderer()
        let presenter = SphericalPreviewPresenter(renderer: renderer)
        let stitch = try await stitch(frameCount: 3, liveView: OwnView(), frames: frames)
        defer { try? FileManager.default.removeItem(at: stitch.url) }
        let item = AVPlayerItem(asset: stitch.playable)
        item.videoComposition = stitch.composition
        item.add(SphericalPreviewOutput.make())
        let player = AVPlayer(playerItem: item)
        let source = SphericalPreviewSource(frames: frames, liveView: OwnView())
        #expect(source.recorder == nil && source.state(at: 0).recordingID == nil)
        presenter.attach(player: player, source: source) { _, _ in nil }
        defer { presenter.detach() }
        while renderer.attempts == 0 {
            presenter.refresh(at: CACurrentMediaTime())
            try await Task.sleep(for: .milliseconds(4))
        }
        #expect(renderer.view == SphericalView(yawDegrees: 40))
        renderer.complete(true)
        while presenter.drawnFrames == 0 { try await Task.sleep(for: .milliseconds(4)) }
        // The view did not change, so there is nothing more to draw.
        #expect(!presenter.refresh(at: CACurrentMediaTime()) && renderer.attempts == 1)
    }

    enum DrawOutcome: CaseIterable {
        case retry, fallback, replacedRecording
    }

    @Test("paused drawing recovers from a failure and records only frames submitted for the active draft", .stitchesOnGPU,
          arguments: DrawOutcome.allCases)
    func pausedDrawCompletion(_ outcome: DrawOutcome) async throws {
        let box = LiveSphericalView(composedView)
        let frames = SphericalPreviewFrames()
        let renderer = ControlledPreviewRenderer()
        let presenter = SphericalPreviewPresenter(renderer: renderer)
        let stitch = try await stitch(frameCount: 12, liveView: box, frames: frames)
        defer { try? FileManager.default.removeItem(at: stitch.url) }
        let item = AVPlayerItem(asset: stitch.playable)
        item.videoComposition = stitch.composition
        item.add(SphericalPreviewOutput.make())
        let player = AVPlayer(playerItem: item)
        box.draft = .recording(draggedView)
        presenter.attach(player: player, source: SphericalPreviewSource(frames: frames, liveView: box)) { _, _ in nil }
        defer { presenter.detach() }

        func waitUntil(timeout: Duration = .seconds(60), _ predicate: () -> Bool) async throws -> Bool {
            let deadline = ContinuousClock.now + timeout
            while !predicate() {
                if ContinuousClock.now >= deadline { return false }
                try await Task.sleep(for: .milliseconds(4))
            }
            return true
        }
        try #require(try await waitUntil {
            presenter.refresh(at: CACurrentMediaTime())
            return renderer.attempts == 1
        })
        // A player records gesture samples directly only when the
        // compositor owns the picture. The surface owns it during this draw.
        #expect(frames.isPresenting)
        #expect(presenter.drawnFrames == 0)

        var expectedSamples = [SphericalViewPath.Sample]()
        switch outcome {
        case .retry, .fallback:
            renderer.complete(false)
            // The player stays paused, with no refresh, wake, or view change.
            try #require(try await waitUntil(timeout: .seconds(2)) { renderer.attempts == 2 })
            if outcome == .retry {
                renderer.complete(true)
                try #require(try await waitUntil { presenter.drawnFrames == 1 })
                #expect(!presenter.layer.isHidden)
                expectedSamples = [.init(time: renderer.seconds, view: draggedView)]
            } else {
                renderer.complete(false)
                try #require(try await waitUntil(timeout: .seconds(2)) { !frames.defersToDisplay })
                #expect(!frames.isPresenting)
                #expect(renderer.attempts == 2)
                #expect(presenter.drawnFrames == 0)
            }
        case .replacedRecording:
            box.draft = nil
            box.draft = .recording(draggedView)
            renderer.complete(true)
            try #require(try await waitUntil { presenter.drawnFrames == 1 })
        }

        _ = box.finishRecording(committing: false) { timeline, samples in
            #expect(samples == expectedSamples)
            return timeline
        }
    }
    #endif
}

#if !os(tvOS)
@MainActor
private final class ControlledPreviewRenderer: SphericalPreviewRendering {
    private(set) var attempts = 0
    private(set) var seconds = 0.0
    private(set) var view: SphericalView?
    private var picture: SphericalPreviewPicture?
    private var completion: (@Sendable (SphericalPreviewPicture?) -> Void)?

    func present(
        _ frame: SphericalLensFrames, view: SphericalView, motion: SphericalMotionCorrection?,
        width: Int, height: Int, on renderer: AVSampleBufferVideoRenderer,
        completion: @escaping @Sendable (SphericalPreviewPicture?) -> Void
    ) {
        attempts += 1
        seconds = frame.seconds
        self.view = view
        picture = frame.lenses.compactMap { $0 }.first.map { SphericalPreviewPicture(pixelBuffer: $0) }
        self.completion = completion
    }

    func complete(_ drawn: Bool) {
        let completion = self.completion
        self.completion = nil
        let submitted = drawn ? picture : nil
        picture = nil
        completion?(submitted)
    }

    func flush(_ renderer: AVSampleBufferVideoRenderer) {}
}
#endif

private nonisolated final class Counter: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0
    var value: Int {
        lock.lock()
        defer { lock.unlock() }
        return count
    }
    func increment() {
        lock.lock()
        count += 1
        lock.unlock()
    }
}
