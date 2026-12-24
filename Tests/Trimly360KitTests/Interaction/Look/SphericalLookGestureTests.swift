//
//  SphericalLookGestureTests.swift
//  Trimly360KitTests
//
//  One look gesture on a 360° player: a drag turns the view, a pinch changes the
//  FOV, the two compose, and the double-tap reset rule depends on what the drag
//  edits.
//

import Foundation
import Testing
@testable import Trimly360Kit

@Suite("Spherical look gesture")
struct SphericalLookGestureTests {
    private typealias Gesture = SphericalLookGesture<Int>

    @Test("with no input the gesture shows the start view")
    func idle() {
        let start = SphericalView(yawDegrees: 30, pitchDegrees: 10, fovDegrees: 80)
        let gesture = Gesture(target: .fileDefault, start: start, viewportWidth: 800)
        #expect(gesture.current == start)
        #expect(!gesture.hasMoved)
    }

    @Test("a drag uses 75 percent of the FOV-to-width turn, from the start view")
    func drag() {
        let start = SphericalView(yawDegrees: 10, pitchDegrees: 0, fovDegrees: 90)
        var gesture = Gesture(target: .clip(1), start: start, viewportWidth: 900)
        gesture.drag(dx: 100, dy: -50)
        // A later translation replaces the earlier one: the system reports the total.
        gesture.drag(dx: 200, dy: 90)
        #expect(gesture.current == SphericalView(yawDegrees: -5, pitchDegrees: 6.75, fovDegrees: 90))
        #expect(gesture.hasMoved)
    }

    @Test("a pinch scales the FOV and clamps it")
    func pinch() {
        var gesture = Gesture(target: .fileDefault, start: SphericalView(), viewportWidth: 800)
        gesture.pinch(scale: 2)
        #expect(gesture.current.fovDegrees == 45)
        gesture.pinch(scale: 100)
        #expect(gesture.current.fovDegrees == SphericalView.fovRange.lowerBound)
        gesture.pinch(scale: 0.01)
        #expect(gesture.current.fovDegrees == SphericalView.fovRange.upperBound)
    }

    @Test("incremental zoom factors multiply, as scroll-wheel and magnify events arrive")
    func incrementalZoom() {
        var gesture = Gesture(target: .fileDefault, start: SphericalView(), viewportWidth: 800)
        gesture.zoom(by: 1.5)
        gesture.zoom(by: 1.2)
        #expect(abs(gesture.current.fovDegrees - 90 / 1.8) < 1e-9)
        gesture.zoom(by: 0)
        gesture.zoom(by: .nan)
        #expect(abs(gesture.current.fovDegrees - 90 / 1.8) < 1e-9)
    }

    @Test("wheel zoom past the FOV limit keeps no dead travel: zooming back responds at once")
    func incrementalZoomStopsAtTheLimit() {
        var gesture = Gesture(target: .fileDefault, start: SphericalView(), viewportWidth: 800)
        let applied = gesture.zoom(by: 0.01)
        #expect(gesture.current.fovDegrees == SphericalView.fovRange.upperBound)
        #expect(abs(applied - 90 / SphericalView.fovRange.upperBound) < 1e-9, "only the part that moved the view")
        gesture.zoom(by: 1.5)
        #expect(abs(gesture.current.fovDegrees - SphericalView.fovRange.upperBound / 1.5) < 1e-9)
        gesture.zoom(by: 1000)
        #expect(gesture.current.fovDegrees == SphericalView.fovRange.lowerBound)
        gesture.zoom(by: 0.5)
        #expect(abs(gesture.current.fovDegrees - SphericalView.fovRange.lowerBound * 2) < 1e-9)
    }

    @Test("drag and pinch compose: the turn uses the start FOV, then the zoom applies")
    func compose() {
        let start = SphericalView()
        var gesture = Gesture(target: .fileDefault, start: start, viewportWidth: 900)
        gesture.drag(dx: 90, dy: 0)
        gesture.pinch(scale: 1.5)
        let expected = start.dragged(dx: 67.5, dy: 0, viewportWidth: 900).zoomed(by: 1.5)
        #expect(gesture.current == expected)
    }

    @Test("a degenerate viewport moves nothing")
    func degenerateViewport() {
        var gesture = Gesture(target: .fileDefault, start: SphericalView(), viewportWidth: 0)
        gesture.drag(dx: 500, dy: 500)
        #expect(gesture.current == SphericalView())
    }

    @Test("double tap: a clip goes back to following the default, the default goes to the front")
    func resetRule() {
        #expect(Gesture.reset(for: .clip(7)) == .clipFollowsDefault(7))
        #expect(Gesture.reset(for: .fileDefault) == .defaultToFront)
        #expect(Gesture.reset(for: .clip(7), path: .init(.back)) == .clipFollowsDefault(7))
        #expect(Gesture.reset(for: .fileDefault, path: .init(.back)) == .defaultToFront)
    }

    @Test("a re-based gesture goes on from the picture now: no jump, and only later input moves it")
    func rebase() {
        let start = SphericalView(yawDegrees: 10, pitchDegrees: 0, fovDegrees: 90)
        var gesture = Gesture(target: .fileDefault, start: start, viewportWidth: 900)
        gesture.drag(dx: 100, dy: 0)
        gesture.pinch(scale: 2)
        let committed = gesture.current
        gesture.rebase(target: .clip(4), start: committed)
        #expect(gesture.target == .clip(4))
        #expect(gesture.current == committed)
        #expect(!gesture.hasMoved, "nothing since the re-base")
        gesture.drag(dx: 160, dy: 0)
        gesture.pinch(scale: 2)
        #expect(gesture.hasMoved)
        #expect(gesture.current == committed.dragged(dx: 45, dy: 0, viewportWidth: 900))
    }

    @Test("a keyboard step wraps the yaw, clamps the pitch and keeps the FOV")
    func keyboardStep() {
        let view = SphericalView(yawDegrees: 170, pitchDegrees: 80, fovDegrees: 60)
        let turned = view.turned(yaw: 15, pitch: 15)
        #expect(turned == SphericalView(yawDegrees: -175, pitchDegrees: 90, fovDegrees: 60))
        #expect(view.turned(yaw: .nan, pitch: 0) == view)
    }
}
