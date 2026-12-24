//
//  PlayerSurface.swift
//  VideoInspector
//
//  Two layers on top of each other: the `AVPlayerLayer`, which shows what the
//  composition stitched, and the layer of `SphericalPreviewPresenter`, which
//  stitches at the display's rate. The presenter hides its layer whenever the
//  picture is on the player's.
//

import AVFoundation
import SwiftUI
import Trimly360Kit

#if os(macOS)
private typealias PlatformView = NSView
#else
private typealias PlatformView = UIView
#endif

private final class SurfaceView: PlatformView {
    private let playerLayer = AVPlayerLayer()
    private let presenter = SphericalPreviewPresenter()

    var shown: SphericalPlayer? {
        didSet {
            if shown !== oldValue { attach() }
        }
    }

    /// An app in the background may not use the GPU.
    var isSuspended = false {
        didSet {
            guard isSuspended != oldValue else { return }
            if isSuspended {
                presenter.suspendForBackground()
            } else {
                presenter.resumeAfterForeground()
            }
        }
    }

    override init(frame: CGRect) {
        super.init(frame: frame)
        #if os(macOS)
        wantsLayer = true
        layer?.addSublayer(playerLayer)
        layer?.addSublayer(presenter.layer)
        #else
        layer.addSublayer(playerLayer)
        layer.addSublayer(presenter.layer)
        #endif
    }

    required init?(coder: NSCoder) { nil }

    /// The display link is one of the screen the view is on, so this waits for a
    /// window.
    private func attach() {
        playerLayer.player = shown?.player
        guard let shown, window != nil else {
            presenter.detach()
            return
        }
        let source = SphericalPreviewSource(frames: shown.frames, liveView: shown.liveView)
        presenter.attach(player: shown.player, source: source) { target, selector in
            #if os(macOS)
            displayLink(target: target, selector: selector)
            #else
            CADisplayLink(target: target, selector: selector)
            #endif
        }
    }

    private func layOutLayers(scale: CGFloat) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        playerLayer.frame = bounds
        presenter.layer.frame = bounds
        CATransaction.commit()
        // The preview is drawn no larger than it is shown.
        presenter.pixelWidth = bounds.width * scale
    }

    #if os(macOS)
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        attach()
    }

    override func layout() {
        super.layout()
        layOutLayers(scale: window?.backingScaleFactor ?? 2)
    }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        needsLayout = true
    }
    #else
    override func didMoveToWindow() {
        super.didMoveToWindow()
        attach()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        layOutLayers(scale: traitCollection.displayScale)
    }
    #endif
}

struct PlayerSurface {
    let player: SphericalPlayer
    let isSuspended: Bool

    private func update(_ view: SurfaceView) {
        view.shown = player
        view.isSuspended = isSuspended
    }
}

#if os(macOS)
extension PlayerSurface: NSViewRepresentable {
    func makeNSView(context: Context) -> NSView { SurfaceView(frame: .zero) }
    func updateNSView(_ view: NSView, context: Context) { (view as? SurfaceView).map(update) }
    static func dismantleNSView(_ view: NSView, coordinator: ()) { (view as? SurfaceView)?.shown = nil }
}
#else
extension PlayerSurface: UIViewRepresentable {
    func makeUIView(context: Context) -> UIView { SurfaceView(frame: .zero) }
    func updateUIView(_ view: UIView, context: Context) { (view as? SurfaceView).map(update) }
    static func dismantleUIView(_ view: UIView, coordinator: ()) { (view as? SurfaceView)?.shown = nil }
}
#endif
