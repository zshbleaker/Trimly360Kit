//
//  SphericalPlayer.swift
//  VideoInspector
//
//  An AVPlayer that shows a 360° video, and what a look gesture needs from it.
//
//  Three objects are shared between the composition and the preview:
//  - `liveView` says where to look. Change it, and no new composition is needed.
//  - `frames` takes the lens frames while a preview draws them itself, so that
//    a drag follows the finger (`PlayerSurface`).
//  - `composition` is kept, to compose a paused frame again.
//
//  This player does not record drags made while it plays: a drag turns the whole
//  video. `SphericalLookPlayer` says what a player that records has to do.
//

import AVFoundation
import Observation
import Trimly360Kit

@Observable
final class SphericalPlayer: SphericalLookPlayer {
    let player = AVPlayer()
    let liveView = LiveSphericalView()
    let frames = SphericalPreviewFrames()
    /// Holds the running gesture.
    let lookSession = SphericalLookSession()

    private let composition: AVVideoComposition
    let duration: Double
    /// Where the player is, in seconds on the clock of the source video.
    private(set) var seconds = 0.0
    /// Where it looks now.
    private(set) var view = SphericalView.front
    private var timeObserver: Any?

    init(asset: AVAsset, layout: SphericalLayout) async throws {
        // The lens tracks, the disabled ones included, and the audio.
        let playable = try await SphericalComposition.playableAsset(from: asset, layout: layout)
        composition = try await SphericalComposition.videoComposition(
            for: playable, layout: layout, liveView: liveView, previewFrames: frames,
            renderSize: SphericalComposition.previewRenderSize
        )
        duration = try await playable.load(.duration).seconds

        let item = AVPlayerItem(asset: playable)
        item.videoComposition = composition
        // How the preview learns which composed frame is on screen.
        item.add(SphericalPreviewOutput.make())
        player.replaceCurrentItem(with: item)

        // The preview took over the drawing, or gave it back.
        frames.setModeObserver { [weak self] in
            Task { @MainActor in self?.redraw() }
        }
        let interval = CMTime(value: 1, timescale: 10)
        timeObserver = player.addPeriodicTimeObserver(forInterval: interval, queue: .main) { [weak self] time in
            MainActor.assumeIsolated { self?.seconds = time.seconds }
        }
    }

    func close() {
        if let timeObserver { player.removeTimeObserver(timeObserver) }
        timeObserver = nil
        frames.setModeObserver(nil)
        player.pause()
        player.replaceCurrentItem(with: nil)
        frames.removeAll()
    }

    // MARK: - Transport

    var isPlaying: Bool { player.timeControlStatus != .paused }

    func togglePlaying() {
        guard player.rate == 0 else {
            player.pause()
            return
        }
        if seconds >= duration - 0.1 { seek(to: 0) }
        player.play()
    }

    func seek(to seconds: Double) {
        self.seconds = seconds
        player.seek(to: CMTime(seconds: seconds, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero)
    }

    // MARK: - The picture

    func setMotion(_ motion: SphericalMotionCorrection?) {
        liveView.motion = motion
        redraw()
    }

    func resetView() {
        liveView.draft = nil
        liveView.timeline = SphericalViewTimeline(entries: [], defaultPath: SphericalViewPath(.front))
        view = .front
        redraw()
    }

    /// Shows a change of the view or of the stabilization. While playing the next
    /// frame does it by itself; a paused frame has to be drawn again.
    private func redraw() {
        if frames.isPresenting {
            frames.noteViewChanged()
        } else if player.rate == 0 {
            // The object that was made here, not the one read back from the item:
            // the item ignores a composition equal to the one it has.
            player.currentItem?.videoComposition = composition
        }
    }

    // MARK: - SphericalLookPlayer

    var lookContext: SphericalLookContext {
        SphericalLookContext(
            player: self,
            // There is nothing to store beyond the live view itself.
            commit: { _, _, _ in true },
            commitRecording: { _ in false },
            reset: { [weak self] in self?.resetView() }
        )
    }

    var sphericalLookTime: Double {
        let time = player.currentTime().seconds
        return time.isFinite ? time : 0
    }

    var sphericalLookRecords: Bool { false }
    var isRecordingSphericalView: Bool { false }

    func sphericalView(at seconds: Double) -> SphericalView {
        liveView.view(at: seconds)
    }

    func sphericalEditTarget(at seconds: Double) -> SphericalViewTimeline<UUID>.Target {
        liveView.editTarget(at: seconds)
    }

    func sphericalPath(for target: SphericalViewTimeline<UUID>.Target) -> SphericalViewPath {
        liveView.timeline.path(for: target)
    }

    func updateSphericalViewDraft(_ view: SphericalView, for target: SphericalViewTimeline<UUID>.Target, at seconds: Double) {
        liveView.draft = .point(view, on: target, at: seconds)
        self.view = view
        redraw()
    }

    func endSphericalViewDraft(committing: Bool) {
        if committing {
            liveView.commitDraft()
        } else {
            liveView.draft = nil
        }
        view = liveView.view(at: sphericalLookTime)
        redraw()
    }

    func beginSphericalRecording(_ view: SphericalView, commit: @escaping (SphericalPathChanges) -> Bool) {}
    func updateSphericalRecording(_ view: SphericalView) {}
    func endSphericalRecording(committing: Bool) {}
}
