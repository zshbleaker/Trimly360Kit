//
//  SphericalViewTests.swift
//  Trimly360KitTests
//
//  The user's view of the sphere: yaw / pitch / FOV in degrees, normalisation,
//  the six presets, the rotation multiplied on the right of every lens matrix,
//  and the gesture arithmetic (pixels to degrees scale with the FOV).
//

import Foundation
import Testing
@testable import Trimly360Kit

@Suite("Spherical view")
struct SphericalViewTests {
    @Test("the default looks straight ahead at 90 degrees; presets cover the six directions")
    func defaults() {
        let view = SphericalView()
        #expect(view.yawDegrees == 0 && view.pitchDegrees == 0 && view.fovDegrees == 90)
        #expect(SphericalView.presets.count == 6)
        #expect(SphericalView.front == SphericalView())
        #expect(SphericalView.back.yawDegrees == 180)
        #expect(SphericalView.left.yawDegrees == -90 && SphericalView.right.yawDegrees == 90)
        #expect(SphericalView.up.pitchDegrees == 90 && SphericalView.down.pitchDegrees == -90)
        #expect(SphericalView.presets.allSatisfy { $0.fovDegrees == 90 })
    }

    @Test("normalisation wraps the yaw, clamps the pitch and the FOV, and keeps finite numbers only")
    func normalisation() {
        #expect(SphericalView(yawDegrees: 190).normalized.yawDegrees == -170)
        #expect(SphericalView(yawDegrees: -180).normalized.yawDegrees == 180)
        #expect(SphericalView(yawDegrees: 180).normalized.yawDegrees == 180)
        #expect(SphericalView(yawDegrees: 725).normalized.yawDegrees == 5)
        #expect(SphericalView(pitchDegrees: 100).normalized.pitchDegrees == 90)
        #expect(SphericalView(pitchDegrees: -100).normalized.pitchDegrees == -90)
        #expect(SphericalView(fovDegrees: 10).normalized.fovDegrees == 30)
        #expect(SphericalView(fovDegrees: 200).normalized.fovDegrees == 200, "past 120 the view widens into a fisheye")
        #expect(SphericalView(fovDegrees: 500).normalized.fovDegrees == 300)
        let nan = SphericalView(yawDegrees: .nan, pitchDegrees: .infinity, fovDegrees: -.infinity).normalized
        #expect(nan == SphericalView())
    }

    @Test("the rotation is Ry(yaw) · Rx(pitch): positive yaw looks right, positive pitch looks up")
    func rotation() {
        let ahead = Vec3(0, 0, 1)
        #expect(Approx.equal(SphericalView.right.rotation.apply(ahead), Vec3(1, 0, 0), tolerance: 1e-12))
        #expect(Approx.equal(SphericalView.left.rotation.apply(ahead), Vec3(-1, 0, 0), tolerance: 1e-12))
        #expect(Approx.equal(SphericalView.back.rotation.apply(ahead), Vec3(0, 0, -1), tolerance: 1e-12))
        // Up is -y in the view frame (y down)
        #expect(Approx.equal(SphericalView.up.rotation.apply(ahead), Vec3(0, -1, 0), tolerance: 1e-12))
        #expect(Approx.equal(SphericalView.down.rotation.apply(ahead), Vec3(0, 1, 0), tolerance: 1e-12))
        let both = SphericalView(yawDegrees: 90, pitchDegrees: 45).rotation
        #expect(Approx.equal(both, Mat3.rotationY(.pi / 2) * Mat3.rotationX(.pi / 4), tolerance: 1e-12))
        #expect(Approx.equal(both.determinant, 1, tolerance: 1e-12))
    }

    @Test("the direction is the forward axis turned by the view: x right, y down, z forward, whatever the zoom")
    func direction() {
        #expect(Approx.equal(SphericalView.front.direction, Vec3(0, 0, 1), tolerance: 1e-12))
        #expect(Approx.equal(SphericalView.right.direction, Vec3(1, 0, 0), tolerance: 1e-12))
        #expect(Approx.equal(SphericalView.up.direction, Vec3(0, -1, 0), tolerance: 1e-12))
        let view = SphericalView(yawDegrees: 30, pitchDegrees: 45, fovDegrees: 200)
        #expect(view.direction == view.rotation.apply(Vec3(0, 0, 1)))
        #expect(Approx.equal(view.direction, Vec3(2.0.squareRoot() / 4, -2.0.squareRoot() / 2, 6.0.squareRoot() / 4), tolerance: 1e-12))
        let centre = ViewportProjection(zoomDegrees: view.fovDegrees).ray(x: 0, y: 0)
        #expect(Approx.equal(view.rotation.apply(centre), view.direction, tolerance: 1e-12))
        // Out of range values are read as they are drawn.
        let past = SphericalView(yawDegrees: .nan, pitchDegrees: 135)
        #expect(Approx.equal(past.direction, Vec3(0, -1, 0), tolerance: 1e-12))
    }

    @Test("a drag moves the view against the finger, pixels to degrees by the FOV over the viewport width")
    func drag() {
        let view = SphericalView()
        // Dragging right by a quarter of the viewport turns the view left by a quarter of the FOV
        let dragged = view.dragged(dx: 100, dy: 0, viewportWidth: 400)
        #expect(dragged.yawDegrees == -22.5 && dragged.pitchDegrees == 0)
        // Dragging down looks up: positive pitch
        let down = view.dragged(dx: 0, dy: 40, viewportWidth: 400)
        #expect(down.pitchDegrees == 9)
        // A narrower FOV moves less for the same pixels
        let zoomed = SphericalView(fovDegrees: 45).dragged(dx: 100, dy: 0, viewportWidth: 400)
        #expect(zoomed.yawDegrees == -11.25)
        // The result is normalised
        let wrapped = SphericalView(yawDegrees: 170).dragged(dx: -200, dy: -1000, viewportWidth: 400)
        #expect(wrapped.yawDegrees == -145 && wrapped.pitchDegrees == -90)
        // A degenerate viewport moves nothing
        #expect(view.dragged(dx: 100, dy: 100, viewportWidth: 0) == view)
    }

    @Test("a pinch scales the FOV and clamps it")
    func pinch() {
        #expect(SphericalView().zoomed(by: 2).fovDegrees == 45)
        #expect(SphericalView().zoomed(by: 0.5).fovDegrees == 180)
        #expect(SphericalView().zoomed(by: 0.1).fovDegrees == 300)
        #expect(SphericalView().zoomed(by: 10).fovDegrees == 30)
        #expect(SphericalView().zoomed(by: 0).fovDegrees == 90, "a zero scale is ignored")
        #expect(SphericalView(fovDegrees: 60).zoomed(by: 1.5).fovDegrees == 40)
    }

    @Test("a view renders through its zoom's projection; a reframe's scale is the render's, beside the view")
    func projection() throws {
        let wide = SphericalView(yawDegrees: 10, pitchDegrees: -90, fovDegrees: 260)
        #expect(wide.projection == ViewportProjection(zoomDegrees: 260))
        let narrowed = SphericalOutputProjection.viewport(wide, halfWidthScale: 0.5)
        #expect(narrowed.viewportProjection == ViewportProjection(zoomDegrees: 260).scalingHalfWidth(by: 0.5))
        #expect(narrowed != .viewport(wide), "a render at another aspect is another render")
        #expect(SphericalOutputProjection.viewport(wide.normalized, halfWidthScale: 0.5).viewportProjection == narrowed.viewportProjection)
    }

    @Test("round-trips through Codable, with defaults for missing keys")
    func codable() throws {
        let view = SphericalView(yawDegrees: 12.5, pitchDegrees: -3, fovDegrees: 75)
        let data = try JSONEncoder().encode(view)
        #expect(try JSONDecoder().decode(SphericalView.self, from: data) == view)
        let partial = try JSONDecoder().decode(SphericalView.self, from: Data(#"{"yawDegrees": 30}"#.utf8))
        #expect(partial == SphericalView(yawDegrees: 30))
        let empty = try JSONDecoder().decode(SphericalView.self, from: Data("{}".utf8))
        #expect(empty == SphericalView())
    }

    @Test("a view is only what a path stores, so every view encoded and decoded is equal to itself")
    func codableRoundTripIsEqual() throws {
        #expect(Mirror(reflecting: SphericalView()).children.map(\.label) == ["yawDegrees", "pitchDegrees", "fovDegrees"],
                "a field added here is stored, synced and compared; a render input goes beside the view")
        let views = SphericalView.presets + SphericalView.analysisDirections + [
            SphericalView(yawDegrees: 12.5, pitchDegrees: -3, fovDegrees: 75),
            SphericalView(yawDegrees: 540, pitchDegrees: 120, fovDegrees: 400).normalized,
            SphericalView(yawDegrees: -179.99, pitchDegrees: -89.5, fovDegrees: 300),
        ]
        for view in views {
            let decoded = try JSONDecoder().decode(SphericalView.self, from: JSONEncoder().encode(view))
            #expect(decoded == view)
            #expect(decoded.hashValue == view.hashValue)
        }
    }
}
