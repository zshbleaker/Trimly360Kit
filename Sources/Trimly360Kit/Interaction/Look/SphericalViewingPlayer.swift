//
//  SphericalViewingPlayer.swift
//  Trimly360Kit
//
//  The player of an app that shows a 360° video and stores nothing about it: a file
//  preview, a viewer. Every one of them needs the same answers for a look gesture and
//  the same two ways to draw a paused frame again, so they are written once, here,
//  over the four objects such a player has anyway.
//

import AVFoundation
import Foundation

/// A ``SphericalLookPlayer`` that only shows a video: a drag turns the picture, and
/// nothing is recorded or stored.
///
/// Conform with the four properties; every other member has an implementation:
///
/// ```swift
/// @MainActor
/// final class Viewer: SphericalViewingPlayer {
///     let player = AVPlayer()
///     let liveView = LiveSphericalView()
///     let frames = SphericalPreviewFrames()
///     private(set) var composition: AVVideoComposition?
/// }
/// ```
///
/// - Give ``sphericalLookContext`` to the look gestures.
/// - Call ``observeSphericalPreviewMode()`` once.
/// - Call ``redrawSphericalPicture()`` after you changed ``liveView`` yourself, for
///   example its ``LiveSphericalView/motion``.
/// - Implement ``sphericalPictureChanged()`` if something of yours follows the view.
///
/// <doc:Playing> shows a whole one. A player that stores the view a drag ends with
/// makes a ``SphericalLookContext`` of its own instead of using
/// ``sphericalLookContext``, and one that records drags conforms to
/// ``SphericalLookPlayer``.
@MainActor
public protocol SphericalViewingPlayer<ClipID>: SphericalNonRecordingLookPlayer, Sendable {
    /// Taken from ``liveView``: `Never` for a `LiveSphericalView()`.
    //
    // Said again, because it is inferred from a property that only this protocol has.
    associatedtype ClipID

    /// The player that shows the video.
    var player: AVPlayer { get }
    /// The view its composition reads.
    var liveView: LiveSphericalView<ClipID> { get }
    /// The frames its composition shares with the preview. Without a preview, a box
    /// that nothing else uses.
    var frames: SphericalPreviewFrames { get }
    /// The composition of the item that plays: the object that was made, not the one
    /// read back from the item, which ignores a composition equal to the one it has.
    /// Nil while there is no item.
    var composition: AVVideoComposition? { get }

    /// The picture is about to be drawn again: the view or the stabilization changed,
    /// or the preview took over the drawing or gave it back. ``liveView`` has the new
    /// state. Does nothing unless you implement it, for a label with the direction for
    /// example, or a clock of your own that has to run.
    func sphericalPictureChanged()
    /// Draws the picture again after ``liveView`` changed. While the video plays, the
    /// next frame does it by itself; a paused frame is drawn by the preview, or
    /// composed again. It calls ``sphericalPictureChanged()`` first.
    func redrawSphericalPicture()
    /// Looks straight ahead again and drops a drag in flight; what a double tap does.
    func resetSphericalView()
}

extension SphericalViewingPlayer {
    public func sphericalPictureChanged() {}

    public func redrawSphericalPicture() {
        sphericalPictureChanged()
        if frames.isPresenting {
            frames.noteViewChanged()
        } else if player.rate == 0, let composition {
            player.currentItem?.videoComposition = composition
        }
    }

    public func resetSphericalView() {
        liveView.draft = nil
        liveView.timeline = SphericalViewTimeline(entries: [], defaultPath: SphericalViewPath(.front))
        redrawSphericalPicture()
    }

    /// Redraws the picture whenever the preview takes over the drawing or gives it
    /// back, which leaves a paused frame made for the other. It sets the observer of
    /// ``frames``; remove it with ``SphericalPreviewFrames/setModeObserver(_:)`` when the
    /// player closes. It does not keep the player alive.
    public func observeSphericalPreviewMode() {
        frames.setModeObserver { [weak self] in
            Task { @MainActor in self?.redrawSphericalPicture() }
        }
    }

    /// The surroundings of a look gesture that stores nothing: every drag is kept in
    /// ``liveView``, and a double tap calls ``resetSphericalView()``. It holds the
    /// player.
    public var sphericalLookContext: SphericalLookContext {
        SphericalLookContext(
            player: self,
            commit: { _, _, _ in true },
            commitRecording: { _ in false },
            reset: { [weak self] in self?.resetSphericalView() }
        )
    }

    // MARK: - SphericalLookPlayer

    /// The time of ``player``, and 0 while it has none.
    public var sphericalLookTime: Double {
        let seconds = player.currentTime().seconds
        return seconds.isFinite ? seconds : 0
    }

    /// The view of ``liveView``.
    public func sphericalView(at seconds: Double) -> SphericalView {
        liveView.view(at: seconds)
    }

    /// What ``liveView`` says a drag edits.
    public func sphericalEditTarget(at seconds: Double) -> SphericalViewTimeline<ClipID>.Target {
        liveView.editTarget(at: seconds)
    }

    /// The path in the timeline of ``liveView``.
    public func sphericalPath(for target: SphericalViewTimeline<ClipID>.Target) -> SphericalViewPath {
        liveView.timeline.path(for: target)
    }

    /// Shows the draft, and redraws if it is another one than before.
    public func updateSphericalViewDraft(
        _ view: SphericalView, for target: SphericalViewTimeline<ClipID>.Target, at seconds: Double
    ) {
        let before = liveView.draft
        liveView.draft = .point(view, on: target, at: seconds)
        if liveView.draft != before { redrawSphericalPicture() }
    }

    /// Keeps the view that is on screen, or puts the old one back and redraws.
    public func endSphericalViewDraft(committing: Bool) {
        guard liveView.draft != nil else { return }
        if committing {
            liveView.commitDraft()
        } else {
            liveView.draft = nil
            redrawSphericalPicture()
        }
    }
}
