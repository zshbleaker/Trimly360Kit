//
//  SphericalImmersiveLookTests.swift
//  Trimly360KitTests
//
//  The immersive look's arithmetic: which way the world faces, how a pinch
//  moves the eye, and that neither can take the viewer out of the sphere.
//

import Foundation
import Testing
@testable import Trimly360Kit

@Suite("Spherical immersive look")
struct SphericalImmersiveLookTests {
    private let ahead = Vec3(0, 0, -1)

    /// Where content at `lon`, `lat` (degrees) is seen from the eye, as a unit direction.
    private func seen(_ look: SphericalImmersiveLook, lon: Double, lat: Double = 0) -> Vec3 {
        let point = look.direction(ofContentAt: lon * .pi / 180, latitude: lat * .pi / 180) - look.eye
        return point / (point * point).sum().squareRoot()
    }

    private func close(_ a: Vec3, _ b: Vec3, _ tolerance: Double = 1e-9) -> Bool {
        let d = a - b
        return (d * d).sum().squareRoot() < tolerance
    }

    @Test("The clip's heading starts straight ahead, level whatever its pitch", arguments: [0.0, 90, -135, 180])
    func startsFacingTheHeading(yaw: Double) {
        let look = SphericalImmersiveLook(facing: SphericalView(yawDegrees: yaw, pitchDegrees: 40, fovDegrees: 60))
        #expect(close(seen(look, lon: yaw), ahead))
        #expect(close(seen(look, lon: yaw + 90), Vec3(1, 0, 0)))
        #expect(close(seen(look, lon: 0, lat: 90), Vec3(0, 1, 0)))
        #expect(look.magnification == 1)
    }

    @Test("A pinch keeps what it points at in place and magnifies by its scale")
    func pinchMagnifiesWhereItPoints() {
        let look = SphericalImmersiveLook(facing: .front)
        let zoomed = look.zoomed(by: 2, toward: ahead)
        #expect(abs(zoomed.magnification - 2) < 1e-9)
        #expect(close(seen(zoomed, lon: 0), ahead))
        // A degree beside it now looks like two.
        let side = seen(zoomed, lon: 1)
        #expect(abs(atan2(side.x, -side.z) * 180 / .pi - 2) < 0.01)
    }

    @Test("A second pinch elsewhere starts from the picture on screen and holds its own point")
    func secondPinchElsewhere() {
        let first = SphericalImmersiveLook(facing: .front).zoomed(by: 2, toward: ahead)
        let right = Vec3(1, 0, 0)
        #expect(first.zoomed(by: 1, toward: right) == first)
        let second = first.zoomed(by: 1.5, toward: right)
        // The content that was seen to the right still is.
        let content = first.contentLongitude(seenAlong: right)
        #expect(close(seen(second, lon: content * 180 / .pi), right, 1e-6))
    }

    @Test("Magnification is clamped at both ends and a pinch out comes home")
    func clamped() {
        let look = SphericalImmersiveLook(facing: .front)
        let most = look.zoomed(by: 100, toward: ahead)
        #expect(abs(most.magnification - SphericalImmersiveLook.maximumMagnification) < 1e-9)
        #expect(look.zoomed(by: 0.2, toward: ahead).magnification == 1)
        let back = most.zoomed(by: 0.5, toward: Vec3(1, 0, 0))
        #expect(abs(back.magnification - 2) < 1e-9)
        #expect(most.zoomed(by: 0.01, toward: ahead).eye == Vec3(0, 0, 0))
    }

    @Test("Nothing sensible comes from a degenerate pinch", arguments: [0.0, -1, .nan, .infinity])
    func degenerateScale(scale: Double) {
        let look = SphericalImmersiveLook(facing: .front).zoomed(by: 2, toward: ahead)
        #expect(look.zoomed(by: scale, toward: ahead) == look)
        #expect(look.zoomed(by: 2, toward: Vec3(0, 0, 0)) == look)
    }

    @Test("A drag turns the world with the hand, zoomed or not")
    func dragTurnsTheWorld() throws {
        for look in [SphericalImmersiveLook(facing: .front), SphericalImmersiveLook(facing: .front).zoomed(by: 3, toward: ahead)] {
            let from = ahead, to = Vec3(1, 0, -1)
            let held = look.contentLongitude(seenAlong: from)
            let turned = look.turned(from: from, to: to)
            #expect(close(seen(turned, lon: held * 180 / .pi), SphericalMath.normalized(to)!, 1e-6))
            #expect(abs(turned.magnification - look.magnification) < 1e-9)
        }
    }

    @Test("A drag across the wrap turns the short way, and one at a pole does not spin")
    func dragEdges() {
        let look = SphericalImmersiveLook(facing: .front)
        let turned = look.turned(from: Vec3(-0.1, 0, 1), to: Vec3(0.1, 0, 1))
        #expect(abs(turned.yaw) < 0.3)
        #expect(look.turned(from: Vec3(0, 1, 0), to: Vec3(0.01, 1, 0)) == look)
    }

    @Test("Reset returns to the opening heading at true size")
    func reset() {
        let look = SphericalImmersiveLook(facing: .right)
        let moved = look.turned(from: ahead, to: Vec3(1, 0, 0)).zoomed(by: 3, toward: ahead)
        #expect(!moved.isAtRest)
        #expect(moved.reset() == look)
        #expect(look.isAtRest)
    }

    @Test("Four presses of a zoom button go from one end to the other, and zooming out says when there is no more")
    func zoomSteps() {
        var look = SphericalImmersiveLook(facing: .front)
        #expect(!look.canZoomOut)
        for _ in 0..<4 { look = look.zoomed(by: SphericalImmersiveLook.zoomStep, toward: ahead) }
        #expect(abs(look.magnification - SphericalImmersiveLook.maximumMagnification) < 1e-9)
        for _ in 0..<4 {
            #expect(look.canZoomOut)
            look = look.zoomed(by: 1 / SphericalImmersiveLook.zoomStep, toward: Vec3(1, 0, 0))
        }
        #expect(!look.canZoomOut)
        #expect(look.isAtRest)
    }
}
