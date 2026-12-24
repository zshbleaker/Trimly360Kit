//
//  SphericalScrollPolicy.swift
//  Trimly360Kit
//
//  Which Mac scroll-wheel events zoom a 360° picture. Only a classic
//  wheel does: a trackpad already has the pinch, and its two-finger
//  slides cross the picture all the time without meaning to zoom; the tail of
//  momentum events after the fingers lift must not keep zooming; and an event
//  outside the surface, in another window or under a sheet is not the
//  picture's. The classification takes plain values so it is tested without
//  an `NSEvent` (the monitor in `SphericalLookSurface` reads them).
//

import Foundation

nonisolated enum SphericalScrollPolicy {
    nonisolated struct Event: Hashable, Sendable {
        /// `scrollingDeltaY`: points when precise, lines for a notched wheel.
        var deltaY: Double
        /// `hasPreciseScrollingDeltas`.
        var isPrecise: Bool
        /// The event carries a scroll phase (`phase` is not empty): a trackpad
        /// or a Magic Mouse, which have a touch surface; a wheel has none.
        var hasPhase: Bool
        /// `momentumPhase` is not empty: the coasting after the fingers lifted.
        var isMomentum: Bool
        /// The pointer is inside the surface, in its window, with no sheet attached.
        var isOverSurface: Bool
    }

    nonisolated enum Decision: Hashable, Sendable {
        /// Leave the event to whoever else wants it.
        case ignore
        /// Take it as a zoom.
        case zoom
    }

    static func decision(for event: Event) -> Decision {
        guard event.isOverSurface, !event.isMomentum, event.deltaY.isFinite, event.deltaY != 0 else { return .ignore }
        // Precise *and* phased is a touch surface (trackpad, Magic Mouse). A
        // mouse with smooth scrolling reports precise deltas without phases.
        if event.isPrecise, event.hasPhase { return .ignore }
        return .zoom
    }

    /// Zoom exponent per unit of `deltaY`: a notch is a line, a smooth wheel
    /// reports points.
    static func zoomRate(isPrecise: Bool) -> Double {
        isPrecise ? 0.005 : 0.06
    }
}
