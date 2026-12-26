//
//  SphericalPreviewPresenter.swift
//  Trimly360Kit
//
//  The layer a 360° file's picture is drawn on, and the loop that draws it:
//  at each display refresh it asks the item's video output which composed
//  frame the player shows, takes that time's lens frames from the preview's
//  box and has them stitched through the view the box holds *now*
//  (`SphericalPreviewFrames` says why that is the only way a drag follows the
//  finger). A drag redraws the frame on screen at the display's rate, playing
//  or paused; nothing is recomposed for it. A drag while playing is a
//  recording, and this is where it is recorded: each frame with the view it
//  was drawn through (`SphericalShownViewRecorder`) — what was recorded is
//  what was on screen, never a frame composed ahead and dropped.
//
//  The layer sits over the `AVPlayerLayer`, the same frame, and is hidden
//  until it holds a picture for the frame the player shows — so a frame the
//  compositor stitched itself (the surface was not attached when it was
//  composed) shows on the player layer underneath, and a flat file never sees
//  this layer at all. With nothing to draw the display
//  link parks itself; a frame arriving or the view changing wakes it.
//
//  tvOS has no look gesture and usually shows a system player this layer could
//  not be part of, so there the compositor stitches.
//

#if !os(tvOS)
import AVFoundation
import Foundation
import QuartzCore

/// What a preview draws from: the frames a composition leaves for it, and the view.
/// The same two objects are given to the composition. Keep them for as long as the
/// player lives, across items.
@MainActor
public struct SphericalPreviewSource {
    /// The frames that wait to be drawn.
    public let frames: SphericalPreviewFrames
    /// The view they are drawn through.
    public let liveView: any SphericalViewSource
    /// The same view, if it records what it is told was shown.
    let recorder: (any SphericalShownViewRecorder)?

    /// The two objects the composition was made with. A drag while playing is recorded
    /// by a ``LiveSphericalView``; any other source is only shown.
    public init(frames: SphericalPreviewFrames, liveView: any SphericalViewSource) {
        self.frames = frames
        self.liveView = liveView
        recorder = liveView as? any SphericalShownViewRecorder
    }

    /// What the frame of `seconds` is drawn with now, and the recording it belongs to.
    func state(at seconds: Double) -> (view: SphericalView, motion: SphericalMotionCorrection?, recordingID: Int?) {
        recorder?.previewState(at: seconds) ?? (liveView.view(at: seconds).normalized, liveView.motion, nil)
    }
}

/// Draws a player's 360° picture at the display's rate, so that a drag follows the
/// finger.
///
/// Put ``layer`` over the `AVPlayerLayer`, with the same frame, and attach the
/// presenter to the player:
///
/// ```swift
/// // The item: `frames` in its composition, and an output to read it by.
/// item.videoComposition = try await SphericalComposition.videoComposition(
///     for: playable, layout: layout, liveView: liveView, previewFrames: frames,
///     renderSize: SphericalComposition.previewRenderSize, configuration: SphericalRenderConfiguration.sourceColor
/// )
/// item.add(SphericalPreviewOutput.make())
///
/// // The view.
/// presenter.attach(player: player, source: .init(frames: frames, liveView: liveView)) { target, selector in
///     view.displayLink(target: target, selector: selector)
/// }
/// presenter.pixelWidth = view.bounds.width * scale
///
/// // A drag.
/// liveView.draft = .point(view, on: target, at: time)
/// frames.noteViewChanged()
/// ```
///
/// The layer hides itself whenever the picture is on the player's layer instead: for
/// an item that is not a 360° one, and when the composition has to stitch itself.
/// Not available on tvOS.
@MainActor
public final class SphericalPreviewPresenter {
    /// The layer the picture is drawn on.
    public let layer = AVSampleBufferDisplayLayer()

    /// The layer's width in pixels; the picture is drawn to fit it, at most at
    /// ``SphericalComposition/previewRenderSize``. Set it when the layer is resized.
    public var pixelWidth: Double = 0 {
        didSet {
            guard pixelWidth != oldValue else { return }
            wake()
        }
    }

    private let renderer: any SphericalPreviewRendering
    private var source: SphericalPreviewSource?
    private weak var player: AVPlayer?
    private var itemObservation: NSKeyValueObservation?
    private weak var item: AVPlayerItem?
    private var output: SphericalPreviewOutput?
    private var link: CADisplayLink?
    private var isSuspended = false

    #if os(iOS) || os(visionOS)
    /// Asked at every refresh: true keeps the display link running although nothing
    /// changes, while the caller waits for ``hasLivePicture(on:)`` after its app came
    /// back to the foreground. Set it before the app goes to the background if
    /// ``foregroundSnapshotBuffer()`` is to be used.
    public var foregroundRecoveryNeedsRefresh: (() -> Bool)?
    /// The latest stitched viewport from either path. AVFoundation may no
    /// longer vend the displayed pixels when the scene begins deactivating.
    private var lastPicture: CVPixelBuffer?
    private var hasComposedPicture = false
    #endif

    /// The frame the player shows, when its lens frames are here to draw.
    private var current: (sequence: Int, frame: SphericalLensFrames)? {
        didSet {
            let presents = current != nil
            if presents != (oldValue != nil) { source?.frames.notePresenting(presents, by: self) }
        }
    }
    /// What was last handed to the display layer successfully.
    private var displayed: DrawKey?
    private var isDrawing = false
    private var consecutiveDrawFailures = 0
    private static let drawFailureLimit = 2
    /// Bumped when the display moves to another item or stops drawing here.
    private var epoch = 0
    private var clockPolicy = SphericalRefreshClockPolicy(framesPerSecond: 60)
    private var timer: DispatchSourceTimer?
    private var usesTimer = false
    /// Pictures handed to the layer since the surface attached.
    private(set) var drawnFrames = 0
    private var outputFrames = 0
    private var missingLensFrames = 0
    /// `missingLensFrames` at the last `preview.progress` line.
    private var reportedMisses = 0
    private var lastDiagnosticTime: CFTimeInterval = 0

    private struct DrawKey: Equatable, Sendable {
        let sequence: Int
        let view: SphericalView
        let motion: SphericalMotionCorrection?
        let width: Int
        let height: Int
    }

    /// A presenter that draws nothing until it is attached.
    public convenience init() {
        self.init(renderer: SphericalPreviewRenderer())
    }

    init(renderer: any SphericalPreviewRendering) {
        self.renderer = renderer
        layer.videoGravity = .resizeAspect
        layer.backgroundColor = CGColor(gray: 0, alpha: 0)
        layer.isHidden = true
    }

    // MARK: - Attachment

    /// Starts drawing `player`'s 360° items. Attaching to another player detaches
    /// from the first.
    ///
    /// - Parameters:
    ///   - player: The player whose layer is underneath.
    ///   - source: The objects its compositions are made with.
    ///   - makeDisplayLink: Makes the display link of the display the layer is on,
    ///     for the target and the selector it is given. The presenter adds it to the
    ///     main run loop and invalidates it. Returning nil enables the fallback timer.
    public func attach(
        player: AVPlayer,
        source: SphericalPreviewSource,
        makeDisplayLink: (Any, Selector) -> CADisplayLink?
    ) {
        attach(player: player, source: source, fallbackFramesPerSecond: 60, makeDisplayLink: makeDisplayLink)
    }

    /// Select the timer rate when the display link is unavailable.
    /// Pass nil for `fallbackFramesPerSecond` to drive refresh manually.
    public func attach(
        player: AVPlayer,
        source: SphericalPreviewSource,
        fallbackFramesPerSecond: Int?,
        makeDisplayLink: (Any, Selector) -> CADisplayLink?
    ) {
        if isAttached, self.player === player, self.source?.frames === source.frames { return }
        detach()
        self.player = player
        self.source = source
        drawnFrames = 0
        link = makeDisplayLink(LinkTarget(self), #selector(LinkTarget.tick(_:)))
        usesTimer = link == nil && fallbackFramesPerSecond != nil
        // Keep the display link's original 30-tick limit. Only the timer
        // needs extra startup time before the first active refresh.
        clockPolicy = usesTimer ? .init(framesPerSecond: fallbackFramesPerSecond ?? 60) : .displayLink
        link?.add(to: .main, forMode: .common)
        // KVO for this key can fire off the main thread; only the hop crosses.
        itemObservation = player.observe(\.currentItem, options: [.new]) { [weak self] _, _ in
            DispatchQueue.main.async { [weak self] in
                MainActor.assumeIsolated { self?.itemChanged() }
            }
        }
        adopt(player.currentItem)
        source.frames.attachDisplay(owner: self) { [weak self] in
            DispatchQueue.main.async { [weak self] in
                MainActor.assumeIsolated { self?.wake() }
            }
        }
    }

    /// Stops drawing. The composition stitches again from the next frame it makes.
    public func detach() {
        guard isAttached else { return }
        source?.frames.detachDisplay(owner: self)
        usesTimer = false
        stopTimer()
        link?.invalidate()
        link = nil
        itemObservation = nil
        adopt(nil)
        source = nil
        player = nil
    }

    /// Whether it draws a player's picture.
    public var isAttached: Bool { source != nil }

    /// Stops drawing while the app is in the background, where it may not use the
    /// GPU.
    public func suspendForBackground() {
        isSuspended = true
        epoch += 1
        stopTimer()
        link?.isPaused = true
        #if os(iOS) || os(visionOS)
        lastPicture = nil
        #endif
    }

    /// Draws again after ``suspendForBackground()``.
    public func resumeAfterForeground() {
        isSuspended = false
        // iOS can discard the displayed image while the item still holds the
        // same paused frame. Draw that frame again without waiting for a seek.
        displayed = nil
        consecutiveDrawFailures = 0
        wake()
    }

    #if os(iOS) || os(visionOS)
    /// The picture shown last, to cover the layer with while the app returns to the
    /// foreground: the system may drop a layer's contents in the background. Nil
    /// when nothing was drawn, or ``foregroundRecoveryNeedsRefresh`` is not set.
    public func foregroundSnapshotBuffer() -> CVPixelBuffer? {
        guard let source, let item, player?.currentItem === item,
              source.frames.isDisplay(self) else { return nil }
        return lastPicture
    }

    /// Whether a current picture is on screen again, on this layer or on
    /// `playerLayer` underneath, so that a cover can go.
    public func hasLivePicture(on playerLayer: AVPlayerLayer) -> Bool {
        guard let source, let player, let item, player.currentItem === item,
              source.frames.isDisplay(self) else { return false }
        if !layer.isHidden {
            let renderer = layer.sampleBufferRenderer
            return displayed != nil && layer.isReadyForDisplay
                && renderer.status != .failed && !renderer.requiresFlushToResumeDecoding
        }
        guard playerLayer.isReadyForDisplay else { return false }
        if output == nil { return true }
        if player.rate != 0 { return lastPicture != nil }
        // A paused layer can still have the compositor's image after a
        // return that did not produce a new video-output frame.
        guard hasComposedPicture, let buffer = playerLayer.displayedPixelBuffer() else { return false }
        return !source.frames.isPlaceholder(buffer)
    }
    #endif

    private func itemChanged() {
        guard let player, player.currentItem !== item else { return }
        adopt(player.currentItem)
    }

    /// `item` is what the player holds now: nothing drawn for the last one
    /// may show over it.
    private func adopt(_ item: AVPlayerItem?) {
        resetDraws()
        // A frozen preview gets another chance with another item (the
        // premises in `SphericalPreviewFrames`).
        if let item, item !== self.item { source?.frames.noteItemChanged() }
        self.item = item
        output = item?.outputs.lazy.compactMap { $0 as? SphericalPreviewOutput }.first
        outputFrames = 0
        missingLensFrames = 0
        reportedMisses = 0
        lastDiagnosticTime = 0
        SphericalLog.write(.info, category: .media, "preview.item output=\(self.output != nil) item=\(item != nil)")
        wake()
    }

    // MARK: - The loop

    /// Something changed: a frame arrived, the view turned, the layer was
    /// resized. The frame on screen is redrawn at once if it needs it — a
    /// drag does not wait for the next refresh — and the link runs again.
    public func wake() {
        guard !isSuspended else { return }
        clockPolicy.wake()
        if usesTimer && timer == nil { startTimer() }
        link?.isPaused = false
        if let source { draw(from: source) }
    }

    fileprivate func tick(_ link: CADisplayLink) {
        let active = refresh(at: link.targetTimestamp)
        if clockPolicy.tick(active: active) == .stop { link.isPaused = true }
    }

    private func startTimer() {
        let interval = clockPolicy.interval
        let timer = DispatchSource.makeTimerSource(queue: .main)
        timer.schedule(deadline: .now(), repeating: interval, leeway: .milliseconds(1))
        timer.setEventHandler { [weak self] in
            MainActor.assumeIsolated {
                guard let self, self.timer != nil else { return }
                let active = self.refresh(at: CACurrentMediaTime() + interval)
                if self.clockPolicy.tick(active: active) == .stop { self.stopTimer() }
            }
        }
        self.timer = timer
        timer.resume()
    }

    private func stopTimer() {
        timer?.cancel()
        timer = nil
    }

    /// One refresh of the display, for a caller without a display link: finds the
    /// frame the player shows then and draws it if it, or the view, changed.
    ///
    /// - Parameter hostTime: When the refresh reaches the screen, in seconds of the
    ///   host clock (`CACurrentMediaTime()`).
    /// - Returns: False when there was nothing to do and nothing is expected: the
    ///   player is paused, or its item is not one this layer draws.
    @discardableResult
    public func refresh(at hostTime: CFTimeInterval) -> Bool {
        guard !isSuspended, let source, let player else { return false }
        if player.currentItem !== item { adopt(player.currentItem) }
        // Another surface draws (a newer one attached while this one is on its
        // way out): the output hands each frame out once, and it is theirs.
        // Taking the paused frame here left the surface that stays black.
        guard source.frames.isDisplay(self) else {
            if current != nil || !layer.isHidden {
                resetDraws()
            }
            return isDrawing
        }
        // This surface is alive: frames may keep waiting for it
        // (`SphericalPreviewFrames.livenessTimeout`).
        source.frames.noteRefresh(by: self)
        // A flat item has no output of ours: nothing to do until the item changes.
        var active = isDrawing || (output != nil && player.rate != 0)
        if let output {
            let time = output.itemTime(forHostTime: hostTime)
            if output.hasNewPixelBuffer(forItemTime: time) {
                var shown = CMTime.invalid
                if let buffer = output.copyPixelBuffer(forItemTime: time, itemTimeForDisplay: &shown) {
                    outputFrames += 1
                    active = true
                    playerShows(buffer, at: shown.seconds, rate: Double(player.rate), frames: source.frames)
                }
            }
        }
        if draw(from: source) { active = true }
        #if os(iOS) || os(visionOS)
        if foregroundRecoveryNeedsRefresh?() == true { active = true }
        #endif
        // A running media clock does not prove that this overlay has a
        // picture. Keep the output, lens queue and display status observable
        // independently — as info only when frames went missing since the last
        // line, else debug, so normal playback does not fill a log.
        if output != nil, player.rate != 0, hostTime - lastDiagnosticTime >= 2 {
            lastDiagnosticTime = hostTime
            let held = source.frames.retainedFrames
            let shown = current?.frame.seconds ?? -1
            let anomalous = missingLensFrames > reportedMisses
            reportedMisses = missingLensFrames
            let line = "preview.progress player=\(String(format: "%.3f", player.currentTime().seconds)) shown=\(String(format: "%.3f", shown)) output=\(self.outputFrames) drawn=\(self.drawnFrames) misses=\(self.missingLensFrames) queued=\(held.count) span=\(String(format: "%.3f…%.3f", held.first ?? -1, held.last ?? -1)) bytes=\(held.bytes) hidden=\(self.layer.isHidden) renderer=\(self.layer.sampleBufferRenderer.status.rawValue) flush=\(self.layer.sampleBufferRenderer.requiresFlushToResumeDecoding)"
            if anomalous { SphericalLog.write(.info, category: .media, line) } else { SphericalLog.write(.debug, category: .media, line) }
        }
        return active
    }

    /// The player moved on to the composed frame `buffer`, of time `seconds`.
    private func playerShows(_ buffer: CVPixelBuffer, at seconds: Double, rate: Double, frames: SphericalPreviewFrames) {
        if let taken = frames.take(at: seconds, rate: rate) {
            current = taken
        } else if !frames.isPlaceholder(buffer) {
            // A frame the compositor stitched: the player layer has the picture.
            // (Unless that time was deferred — then the placeholder came back
            // unrecognizable, and the box stops deferring.)
            frames.noteComposedFrame(at: seconds)
            if current != nil || !layer.isHidden { resetDraws() }
            #if os(iOS) || os(visionOS)
            if foregroundRecoveryNeedsRefresh != nil {
                hasComposedPicture = true
                lastPicture = buffer
            }
            #endif
        } else {
            missingLensFrames += 1
            // Kept up while playing, the picture is frozen: the box falls back.
            frames.noteMissingLensFrames(rate: rate)
        }
        // A placeholder with no lens frames (the queue gave them up): the
        // picture on screen stays until the next frame that has them.
    }

    /// Draws the frame on screen if what it should look like changed. True
    /// while there is drawing to do.
    @discardableResult
    private func draw(from source: SphericalPreviewSource) -> Bool {
        guard !isSuspended, let current, player?.currentItem === item,
              source.frames.isDisplay(self), source.frames.defersToDisplay else { return false }
        let size = SphericalPreviewRenderer.renderSize(forPixelWidth: pixelWidth)
        let seconds = current.frame.seconds
        let (view, motion, recordingID) = source.state(at: seconds)
        let key = DrawKey(sequence: current.sequence, view: view, motion: motion, width: size.width, height: size.height)
        guard key != displayed else { return false }
        // One draw at a time: a refresh that finds the last one still running
        // is skipped, and the next takes the newest view.
        guard !isDrawing else { return true }
        isDrawing = true
        let epoch = epoch
        renderer.present(
            current.frame, view: view, motion: motion, width: size.width, height: size.height,
            on: layer.sampleBufferRenderer
        ) { [weak self] picture in
            DispatchQueue.main.async { [weak self] in
                MainActor.assumeIsolated {
                    self?.finishedDrawing(picture, key: key, at: seconds, recordingID: recordingID, epoch: epoch)
                }
            }
        }
        return true
    }

    private func finishedDrawing(_ picture: SphericalPreviewPicture?, key: DrawKey, at seconds: Double, recordingID: Int?, epoch: Int) {
        isDrawing = false
        guard let source else { return }
        // The finger may have moved or the item changed while this was drawing.
        defer { draw(from: source) }
        guard epoch == self.epoch, player?.currentItem === item,
              source.frames.isDisplay(self), source.frames.defersToDisplay else { return }
        if picture != nil {
            displayed = key
            consecutiveDrawFailures = 0
            drawnFrames += 1
            #if os(iOS) || os(visionOS)
            if foregroundRecoveryNeedsRefresh != nil {
                hasComposedPicture = false
                lastPicture = picture?.pixelBuffer
            }
            #endif
            show()
            if let recordingID {
                source.recorder?.recordShown(key.view, at: seconds, recordingID: recordingID)
            }
        } else {
            consecutiveDrawFailures += 1
            if consecutiveDrawFailures >= Self.drawFailureLimit {
                // Keep the last good picture until the compositor replaces it.
                current = nil
                source.frames.noteRenderingFailed(by: self)
            }
        }
    }

    // MARK: - Visibility

    private func resetDraws() {
        epoch += 1
        current = nil
        displayed = nil
        consecutiveDrawFailures = 0
        #if os(iOS) || os(visionOS)
        hasComposedPicture = false
        lastPicture = nil
        #endif
        // A draw may be queued even when its first frame has yet to make the layer visible.
        if isDrawing || !layer.isHidden { renderer.flush(layer.sampleBufferRenderer) }
        hide()
    }

    private func show() {
        guard layer.isHidden else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        layer.isHidden = false
        CATransaction.commit()
    }

    private func hide() {
        guard !layer.isHidden else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        layer.isHidden = true
        CATransaction.commit()
    }
}

/// The display link's target. A link retains its target, so this one holds
/// the presenter weakly and stops the link once the presenter is gone.
@MainActor
private final class LinkTarget: NSObject {
    private weak var presenter: SphericalPreviewPresenter?

    init(_ presenter: SphericalPreviewPresenter) {
        self.presenter = presenter
    }

    @objc func tick(_ link: CADisplayLink) {
        guard let presenter else {
            link.invalidate()
            return
        }
        presenter.tick(link)
    }
}
#endif
