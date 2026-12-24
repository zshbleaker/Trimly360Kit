//
//  SphericalScrollPolicyTests.swift
//  Trimly360KitTests
//
//  Which scroll-wheel events zoom a 360° picture on the Mac: a classic wheel does;
//  a trackpad's phased scroll, its momentum tail and an event over an overlay do
//  not.
//

import Testing
@testable import Trimly360Kit

@Suite("360° scroll-wheel policy")
struct SphericalScrollPolicyTests {
    private func decide(
        deltaY: Double = 3, precise: Bool = false, phased: Bool = false, momentum: Bool = false, overSurface: Bool = true
    ) -> SphericalScrollPolicy.Decision {
        SphericalScrollPolicy.decision(for: .init(
            deltaY: deltaY, isPrecise: precise, hasPhase: phased, isMomentum: momentum, isOverSurface: overSurface
        ))
    }

    @Test("a classic notched wheel over the picture zooms")
    func wheelZooms() {
        #expect(decide() == .zoom)
    }

    @Test("a smooth wheel without scroll phases still zooms")
    func smoothWheelZooms() {
        #expect(decide(precise: true, phased: false) == .zoom)
    }

    @Test("a trackpad scroll (precise, phased) never zooms; the pinch does that")
    func trackpadIgnored() {
        #expect(decide(precise: true, phased: true) == .ignore)
    }

    @Test("momentum events are ignored, so a zoom does not coast on")
    func momentumIgnored() {
        #expect(decide(momentum: true) == .ignore)
        #expect(decide(precise: true, phased: true, momentum: true) == .ignore)
    }

    @Test("an event that is not over the picture, or has no delta, is ignored")
    func notOverSurface() {
        #expect(decide(overSurface: false) == .ignore)
        #expect(decide(deltaY: 0) == .ignore)
        #expect(decide(deltaY: .nan) == .ignore)
    }

    @Test("the zoom factor rate: a wheel notch is steeper than a smooth wheel's point")
    func rates() {
        #expect(SphericalScrollPolicy.zoomRate(isPrecise: false) == 0.06)
        #expect(SphericalScrollPolicy.zoomRate(isPrecise: true) == 0.005)
    }
}
