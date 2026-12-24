//
//  SphericalWheelZoom.swift
//  Trimly360Kit
//
//  A scroll-wheel tick on a 360° picture eased in over a few frames rather
//  than applied at once. A wheel reports discrete ticks, and an accelerated
//  one several lines a tick: applied as they come, the FOV steps by 17–85° in
//  a frame and holds for the next, live and — since a playing look gesture
//  records the frames shown — in the view path too. The ticks still add up to exactly what they asked for; the
//  zoom only spreads it, approaching it exponentially (`timeConstant`) in the
//  log of the zoom, so a zoom in and a zoom out of the same ratio feel alike.
//  A tick the other way drops what was left of the earlier ones: reversing
//  must answer at once. `SphericalLookSession` steps it every frame.
//
//  Pure logic: Foundation only.
//

import Foundation

nonisolated struct SphericalWheelZoom: Sendable {
    /// Seconds of the exponential approach: a tick is about 95% applied
    /// after three of these (≈ 0.18 s).
    static let timeConstant = 0.06
    /// Below this much log zoom left (0.1%), the rest is applied at once.
    static let settleLog = 0.001

    /// The log of the zoom asked for and not yet applied.
    private(set) var pendingLog = 0.0

    var isSettled: Bool { pendingLog == 0 }

    /// One more tick (`> 1` zooms in).
    mutating func add(_ factor: Double) {
        guard factor > 0, factor.isFinite, factor != 1 else { return }
        let tick = log(factor)
        pendingLog = (tick > 0) == (pendingLog > 0) ? pendingLog + tick : tick
    }

    /// Drops what is left: the view hit its zoom limit, or the gesture ended.
    mutating func stop() { pendingLog = 0 }

    /// The factor to apply `seconds` after the previous step.
    mutating func step(seconds: Double) -> Double {
        guard !isSettled, seconds.isFinite, seconds > 0 else { return 1 }
        var applied = pendingLog * (1 - exp(-seconds / Self.timeConstant))
        if abs(pendingLog - applied) < Self.settleLog {
            applied = pendingLog
            pendingLog = 0
        } else {
            pendingLog -= applied
        }
        return exp(applied)
    }
}
