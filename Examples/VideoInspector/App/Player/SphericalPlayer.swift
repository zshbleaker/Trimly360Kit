//
//  SphericalPlayer.swift
//  VideoInspector
//
//  An AVPlayer that shows a 360° video.
//
//  Three objects are shared between the composition and the preview:
//  - `liveView` says where to look. Change it, and no new composition is needed.
//  - `frames` takes the lens frames while a preview draws them itself, so that
//    a drag follows the finger (`PlayerSurface`).
//  - `composition` is kept, to compose a paused frame again.
//
//  With these and the `AVPlayer` it is a `SphericalViewingPlayer`, which answers
//  the look gestures and draws a paused frame again: a drag turns the whole video,
//  and nothing is stored. A player that records drags is a `SphericalLookPlayer`.
//

import AVFoundation
import Observation
import Trimly360Kit

@Observable
final class SphericalPlayer: SphericalViewingPlayer {
    let player = AVPlayer()
    let liveView = LiveSphericalView()
    let frames = SphericalPreviewFrames()
    /// Holds the running gesture.
    let lookSession = SphericalLookSession()

    let composition: AVVideoComposition?
    let duration: Double
    /// Where the player is, in seconds on the clock of the source video.
    private(set) var seconds = 0.0
    /// Where it looks now.
    private(set) var view = SphericalView.front
    private var timeObserver: Any?

    init(asset: AVAsset, layout: SphericalLayout) async throws {
        // The lens tracks, the disabled ones included, and the audio.
        let playable = try await SphericalComposition.playableAsset(from: asset, layout: layout)
        let composition = try await SphericalComposition.videoComposition(
            for: playable, layout: layout, liveView: liveView, previewFrames: frames,
            renderSize: SphericalComposition.previewRenderSize, configuration: SphericalRenderConfiguration.sourceColor
        )
        self.composition = composition
        duration = try await playable.load(.duration).seconds

        let item = AVPlayerItem(asset: playable)
        item.videoComposition = composition
        // How the preview learns which composed frame is on screen.
        item.add(SphericalPreviewOutput.make())
        player.replaceCurrentItem(with: item)

        // The preview takes over the drawing, or gives it back.
        observeSphericalPreviewMode()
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
        redrawSphericalPicture()
    }

    /// Every change of the view comes through here, by a drag, a double tap or the
    /// line above.
    func sphericalPictureChanged() {
        view = liveView.view(at: sphericalLookTime)
    }
}
