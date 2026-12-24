//
//  SphericalWheelZoomTests.swift
//  Trimly360KitTests
//
//  A scroll-wheel tick eased in over a few frames instead of applied at once.
//

import Foundation
import Testing
@testable import Trimly360Kit

@Suite("Spherical wheel zoom")
struct SphericalWheelZoomTests {
    private let frame = 1.0 / 60

    @Test("a tick is spread over frames and adds up to the whole factor")
    func easesIn() {
        var zoom = SphericalWheelZoom()
        zoom.add(2)
        let first = zoom.step(seconds: frame)
        #expect(first > 1 && first < 1.5, "one frame applies part of the tick, not all of it")
        var total = first
        for _ in 0..<60 { total *= zoom.step(seconds: frame) }
        #expect(abs(total - 2) < 1e-9)
        #expect(zoom.isSettled)
    }

    @Test("it settles within a fraction of a second")
    func settles() {
        var zoom = SphericalWheelZoom()
        zoom.add(3)
        var elapsed = 0.0
        while !zoom.isSettled, elapsed < 2 {
            _ = zoom.step(seconds: frame)
            elapsed += frame
        }
        #expect(zoom.isSettled)
        #expect(elapsed < 0.6)
    }

    @Test("ticks in the same direction add up; a tick the other way drops what was left")
    func accumulatesAndReverses() {
        var zoom = SphericalWheelZoom()
        zoom.add(1.2)
        zoom.add(1.5)
        var total = 1.0
        while !zoom.isSettled { total *= zoom.step(seconds: frame) }
        #expect(abs(total - 1.8) < 1e-9)

        zoom.add(4)
        _ = zoom.step(seconds: frame)
        zoom.add(0.5)
        total = 1.0
        while !zoom.isSettled { total *= zoom.step(seconds: frame) }
        #expect(abs(total - 0.5) < 1e-9, "the zoom-in left over does not delay the zoom-out")
    }

    @Test("stopping drops what is left; nonsense ticks and times change nothing")
    func stopsAndIgnoresNonsense() {
        var zoom = SphericalWheelZoom()
        zoom.add(2)
        zoom.stop()
        #expect(zoom.isSettled)
        #expect(zoom.step(seconds: frame) == 1)
        zoom.add(0)
        zoom.add(.nan)
        zoom.add(-1)
        #expect(zoom.isSettled)
        zoom.add(2)
        #expect(zoom.step(seconds: .nan) == 1)
        #expect(zoom.step(seconds: -1) == 1)
        #expect(!zoom.isSettled)
    }
}
