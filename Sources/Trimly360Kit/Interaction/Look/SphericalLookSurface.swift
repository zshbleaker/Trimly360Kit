//
//  SphericalLookSurface.swift
//  Trimly360Kit
//
//  The look gestures on a 360° picture: a drag turns the view, a pinch changes the
//  FOV, a double tap / double click resets it, and on the Mac the scroll wheel
//  zooms too — all fed to a `SphericalLookSession`.
//
//  Inert while not `enabled`: the gestures stay installed but masked off, so
//  the host of the picture is never rebuilt when the file changes kind.
//
//  A drag or pinch the system takes away (Control Center, a call, a sheet,
//  ⌘Tab) never gets its `.onEnded`; only its `@GestureState` resets. The reset
//  ends the input too, committing like a lift: the order of `.onEnded` and the
//  reset is not specified, so both end the same way and whichever comes second
//  finds the input gone. A drag left open would carry its old target and start
//  time into the next one.
//

// tvOS has no drag or magnify gesture; it offers view presets instead.
#if !os(tvOS)
import SwiftUI

@MainActor
extension View {
    /// Adds the gestures for looking around in a 360° picture to the view that shows
    /// it: a drag turns it, a pinch zooms, a double tap puts it back, and on the Mac
    /// the scroll wheel zooms.
    ///
    /// Not available on tvOS.
    ///
    /// - Parameters:
    ///   - enabled: Whether the gestures work. The view is not rebuilt when this
    ///     changes.
    ///   - session: Holds the running gesture.
    ///   - context: What the gesture turns, and who stores the result.
    ///   - cropWidth: The width of the picture this view shows against a 16:9
    ///     picture of the same height:
    ///     ``SphericalExportMode/viewportTangentScale`` for a reframe of another
    ///     shape, else 1.
    ///   - onHoldChanged: If given, a long press is recognised as well and reported
    ///     here when it begins and ends. It does not turn the picture.
    public func sphericalLookGestures(
        enabled: Bool,
        session: SphericalLookSession,
        context: SphericalLookContext,
        cropWidth: Double = 1,
        onHoldChanged: ((Bool) -> Void)? = nil
    ) -> some View {
        modifier(SphericalLookGestures(
            enabled: enabled, session: session, context: context, cropWidth: cropWidth, onHoldChanged: onHoldChanged
        ))
    }
}

@MainActor
private struct SphericalLookGestures: ViewModifier {
    let enabled: Bool
    let session: SphericalLookSession
    let context: SphericalLookContext
    let cropWidth: Double
    let onHoldChanged: ((Bool) -> Void)?

    private static let dragDistance: CGFloat = 4
    @State private var surfaceSize: CGSize = .zero
    @GestureState private var isHolding = false
    @GestureState private var isDragging = false
    @GestureState private var isPinching = false

    /// The full 16:9 stitch's width on screen, including the part hidden by a
    /// portrait/square frame. Stored FOV describes that uncropped picture, so
    /// dragging must use its width to keep the same pixels-to-degrees scale.
    private var viewportWidth: Double {
        let aspect = SphericalComposition.previewRenderSize
        guard aspect.height > 0, cropWidth > 0 else { return surfaceSize.width }
        return min(surfaceSize.width / cropWidth, surfaceSize.height * aspect.width / aspect.height)
    }

    func body(content: Content) -> some View {
        withLookGesture(
            content
                .onGeometryChange(for: CGSize.self) { $0.size } action: { surfaceSize = $0 }
                .gesture(resetGesture, including: mask)
                .onChange(of: isDragging) { _, down in
                    if !down { session.end(.drag, committing: true, in: context) }
                }
                .onChange(of: isPinching) { _, down in
                    if !down { session.end(.pinch, committing: true, in: context) }
                }
        )
            #if os(macOS)
            .background {
                SphericalScrollWheelMonitor(isEnabled: enabled) { deltaY, isPrecise in
                    let rate = SphericalScrollPolicy.zoomRate(isPrecise: isPrecise)
                    session.wheel(factor: exp(deltaY * rate), viewportWidth: viewportWidth, in: context)
                }
                .allowsHitTesting(false)
            }
            #endif
    }

    @ViewBuilder
    private func withLookGesture(_ content: some View) -> some View {
        if let onHoldChanged {
            // A move past the drag threshold before the hold fires fails the
            // press. Once the press wins, its trailing drag owns the touch
            // until release, even if the pointer travels farther.
            content
                .gesture(holdGesture.exclusively(before: lookGesture), including: mask)
                .onChange(of: isHolding) { _, holding in onHoldChanged(holding) }
                .onDisappear { if isHolding { onHoldChanged(false) } }
        } else {
            content.gesture(lookGesture, including: mask)
        }
    }

    /// `.subviews` switches this gesture off and leaves the surface's own.
    private var mask: GestureMask { enabled ? .gesture : .subviews }

    private var resetGesture: some Gesture {
        TapGesture(count: 2).onEnded { session.reset(in: context) }
    }

    private var holdGesture: some Gesture {
        LongPressGesture(minimumDuration: 0.35, maximumDistance: Self.dragDistance)
            .sequenced(before: DragGesture(minimumDistance: 0))
            .updating($isHolding) { value, holding, _ in
                if case .second(true, _) = value { holding = true }
            }
    }

    private var lookGesture: some Gesture {
        DragGesture(minimumDistance: Self.dragDistance)
            .updating($isDragging) { _, down, _ in down = true }
            .onChanged { value in
                session.drag(
                    dx: value.translation.width,
                    dy: value.translation.height,
                    viewportWidth: viewportWidth,
                    in: context
                )
            }
            .onEnded { _ in session.end(.drag, committing: true, in: context) }
            .simultaneously(with:
                MagnifyGesture()
                    .updating($isPinching) { _, down, _ in down = true }
                    .onChanged { value in
                        session.pinch(scale: value.magnification, viewportWidth: viewportWidth, in: context)
                    }
                    .onEnded { _ in session.end(.pinch, committing: true, in: context) }
            )
    }
}

#if os(macOS)
import AppKit

/// Scroll-wheel events over the surface, as a zoom. SwiftUI has no scroll
/// gesture, and the video host is an `NSView` that would pass the event up to
/// nothing, so a local monitor takes the events whose point is inside this
/// view's bounds (the view sits behind the picture and is never hit), in its
/// own window with no sheet attached (`SphericalScrollPolicy` decides the
/// rest: no trackpad, no momentum). No AppKit hit test: the look gesture is a
/// SwiftUI layer over the whole picture, so `hitTest` answers the hosting view
/// everywhere and could not tell the picture from the player's own controls.
@MainActor
private struct SphericalScrollWheelMonitor: NSViewRepresentable {
    let isEnabled: Bool
    /// `deltaY` points (or lines for a notched wheel), `isPrecise` for a trackpad.
    let onScroll: (Double, Bool) -> Void

    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        context.coordinator.attach(to: view)
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        context.coordinator.isEnabled = isEnabled
        context.coordinator.onScroll = onScroll
    }

    static func dismantleNSView(_ nsView: NSView, coordinator: Coordinator) {
        coordinator.detach()
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    @MainActor
    final class Coordinator {
        var isEnabled = false
        var onScroll: ((Double, Bool) -> Void)?
        private weak var view: NSView?
        private var monitor: Any?

        func attach(to view: NSView) {
            self.view = view
            monitor = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { [weak self] event in
                // AppKit calls monitors on the main thread; `NSEvent` is not Sendable.
                // Safety: `assumeIsolated` below runs synchronously on that same
                // thread, so the event never crosses threads.
                nonisolated(unsafe) let event = event
                let consumed = MainActor.assumeIsolated { self?.handle(event) ?? false }
                return consumed ? nil : event
            }
        }

        func detach() {
            if let monitor { NSEvent.removeMonitor(monitor) }
            monitor = nil
        }

        /// Whether the event was taken as a zoom.
        private func handle(_ event: NSEvent) -> Bool {
            guard isEnabled, let view, let window = view.window, event.window === window,
                  window.attachedSheet == nil
            else { return false }
            let point = view.convert(event.locationInWindow, from: nil)
            guard view.bounds.contains(point) else { return false }
            let decision = SphericalScrollPolicy.decision(for: .init(
                deltaY: Double(event.scrollingDeltaY),
                isPrecise: event.hasPreciseScrollingDeltas,
                hasPhase: !event.phase.isEmpty,
                isMomentum: !event.momentumPhase.isEmpty,
                isOverSurface: true
            ))
            guard decision == .zoom else { return false }
            onScroll?(Double(event.scrollingDeltaY), event.hasPreciseScrollingDeltas)
            return true
        }
    }
}
#endif
#endif
