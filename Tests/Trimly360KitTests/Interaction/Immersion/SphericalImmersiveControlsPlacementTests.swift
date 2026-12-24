//
//  SphericalImmersiveControlsPlacementTests.swift
//  Trimly360KitTests
//
//  Where an immersed viewer finds the controls: always before them, whichever
//  way they face, and still while they look about.
//

import Foundation
import simd
import Testing
@testable import Trimly360Kit

@Suite("Spherical immersive controls placement")
struct SphericalImmersiveControlsPlacementTests {
    private typealias Placement = SphericalImmersiveControlsPlacement

    /// A head turned `bearing` to the right and `pitch` up, in degrees.
    private func head(_ bearing: Double, pitch: Double = 0, at position: Vec3 = Vec3(0, 1.4, 0)) -> Placement.Head {
        let b = bearing * .pi / 180, p = pitch * .pi / 180
        return .init(
            position: position,
            ahead: Vec3(sin(b) * cos(p), sin(p), -cos(b) * cos(p)),
            right: Vec3(cos(b), 0, sin(b))
        )
    }

    /// Degrees between where the panel is seen and straight ahead of `head`.
    private func offCentre(_ placement: Placement, _ head: Placement.Head) -> Double {
        acos(min(1, max(-1, simd_dot(simd_normalize(placement.position - head.position), head.ahead)))) * 180 / .pi
    }

    private func settle(_ placement: inout Placement, _ head: Placement.Head, seconds: Double = 2) {
        for _ in 0..<Int(seconds * 90) { placement.follow(head, seconds: 1.0 / 90) }
    }

    @Test("It opens in view at its distance, facing the viewer, whichever way they face",
          arguments: [0.0, 90, -135, 180], [-89.9, -30, 0, 30, 89.9])
    func opensInView(bearing: Double, pitch: Double) {
        let head = head(bearing, pitch: pitch)
        let placement = Placement(before: head)
        #expect(offCentre(placement, head) < 35)
        let away = placement.position - head.position
        #expect(abs(simd_length(away) - Placement.distance) < 1e-9)
        // A panel's face looks along its own +z.
        let face = placement.orientation.act(Vec3(0, 0, 1))
        #expect(simd_length(face + simd_normalize(away)) < 1e-9)
        // And its top is the viewer's up.
        #expect(simd_dot(placement.orientation.act(Vec3(0, 1, 0)), simd_cross(head.right, head.ahead)) > 0.9)
    }

    @Test("Looking level, it is below the line of sight and leaves the middle clear")
    func belowTheSight() {
        let head = head(0)
        let placement = Placement(before: head)
        #expect(placement.position.y < head.position.y)
        #expect((10...25).contains(offCentre(placement, head)))
    }

    @Test("A look about leaves it where it is")
    func staysForAGlance() {
        var placement = Placement(before: head(0))
        let opened = placement
        settle(&placement, head(16))
        settle(&placement, head(-14, pitch: 4, at: Vec3(0.1, 1.45, 0)))
        // Looking down at it must not push it further down.
        settle(&placement, head(8, pitch: -20))
        #expect(placement == opened)
    }

    /// Degrees from straight ahead of `head` to the panel: to the right, and down.
    private func seen(_ placement: Placement, from head: Placement.Head) -> (across: Double, below: Double) {
        let away = placement.position - head.position
        let up = simd_cross(head.right, head.ahead)
        let depth = simd_dot(away, head.ahead)
        return (atan2(simd_dot(away, head.right), depth) * 180 / .pi, atan2(-simd_dot(away, up), depth) * 180 / .pi)
    }

    /// The simulator can show as little as 44° to either side and 28° up and
    /// down (measured on a capture), less than a headset. The
    /// panel is 30° wide, so this is all of it, in the lower half.
    private func expectLowerMiddle(_ placement: Placement, _ head: Placement.Head, _ what: String) {
        let seen = seen(placement, from: head)
        #expect(abs(seen.across) < 24, "\(what): \(seen.across)° to the side")
        #expect((-5..<26).contains(seen.below), "\(what): \(seen.below)° below")
    }

    @Test("However the viewer turns, it stays in the lower middle of the picture",
          arguments: [10.0, 20, 30, 34, 60], [-89.0, -60, -30, -10, 0, 8, 15, 30, 80])
    func staysInThePicture(bearing: Double, pitch: Double) {
        for side in [1.0, -1] {
            var placement = Placement(before: head(0))
            let turned = head(side * bearing, pitch: pitch)
            settle(&placement, turned)
            expectLowerMiddle(placement, turned, "turned")
            // And back up from there.
            settle(&placement, head(0))
            expectLowerMiddle(placement, head(0), "back")
        }
    }

    /// It must not lie in the middle of the picture then, nor off to a side.
    @Test("Looking straight down it is below the sight too, and comes along when the viewer turns or moves there")
    func straightDown() {
        let down = head(0, pitch: -85)
        var placement = Placement(before: down)
        #expect((15...21).contains(seen(placement, from: down).below))
        #expect(abs(seen(placement, from: down).across) < 1)
        let spun = head(100, pitch: -85)
        settle(&placement, spun)
        expectLowerMiddle(placement, spun, "spun")
        // Its top is the viewer's up, not turned on its side.
        #expect(simd_dot(placement.orientation.act(Vec3(1, 0, 0)), spun.right) > 0.9)
        for step in [Vec3(0.4, 0, 0), Vec3(-0.4, 0, 0), Vec3(0, 0.4, 0), Vec3(0, -0.4, 0), Vec3(0, 0, 0.4)] {
            let moved = head(100, pitch: -85, at: spun.position + step)
            settle(&placement, moved)
            expectLowerMiddle(placement, moved, "moved \(step)")
            let distance = simd_length(placement.position - moved.position)
            #expect((1.0...1.6).contains(distance), "\(distance) m away")
        }
    }

    @Test("Turned away from, it comes round to the front and rests there", arguments: [60.0, -100, 180])
    func comesRound(bearing: Double) {
        var placement = Placement(before: head(0))
        let turned = head(bearing)
        for _ in 0..<180 {
            placement.follow(turned, seconds: 1.0 / 90)
            // Round the viewer, never through them.
            #expect(abs(simd_length(placement.position - turned.position) - Placement.distance) < 1e-9)
        }
        #expect(offCentre(placement, turned) < 25)
        let rested = placement
        settle(&placement, turned, seconds: 0.5)
        #expect(placement == rested)
    }

    @Test("It comes round the short way across straight behind")
    func shortWay() {
        var placement = Placement(before: head(150))
        placement.follow(head(-150), seconds: 1.0 / 90)
        #expect(placement.bearing > 150 * .pi / 180)
    }

    @Test("A viewer who walks off takes it along")
    func followsAWalk() {
        var placement = Placement(before: head(0))
        let walked = head(0, at: Vec3(1, 1.4, -2))
        settle(&placement, walked)
        #expect(abs(simd_length(placement.position - walked.position) - Placement.distance) < 0.03)
    }

    @Test("A head is told from where the viewer stood when the space opened", arguments: [0.0, 50, -98, 170])
    func fromTheOpening(bearing: Double) {
        let place = Vec3(0.6, 1.1, -0.9)
        let opening = head(bearing, pitch: 12, at: place)
        let start = opening.seen(from: opening)
        #expect(simd_length(start.position - Vec3(0, 1.1, 0)) < 1e-9)
        #expect(abs(start.bearing) < 1e-9)
        #expect(abs(start.ahead.y - opening.ahead.y) < 1e-9, "it stays level: only the heading goes")
        // Turned 30° to the right since, and a metre the way they first faced.
        let b = bearing * .pi / 180
        let later = head(bearing + 30, at: place + Vec3(sin(b), 0, -cos(b))).seen(from: opening)
        #expect(abs(later.bearing - 30 * .pi / 180) < 1e-9)
        #expect(simd_length(later.position - Vec3(0, 1.1, -1)) < 1e-9)
        #expect(simd_length(later.right - Vec3(cos(Double.pi / 6), 0, sin(Double.pi / 6))) < 1e-9)
    }

    @Test("A step of no time, or of nonsense, moves nothing", arguments: [0.0, -1, .nan, .infinity])
    func degenerateStep(seconds: Double) {
        var placement = Placement(before: head(0))
        let opened = placement.position
        placement.follow(head(180), seconds: seconds)
        #expect(placement.position == opened)
    }
}
