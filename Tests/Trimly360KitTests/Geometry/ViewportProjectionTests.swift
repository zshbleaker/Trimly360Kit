//
//  ViewportProjectionTests.swift
//  Trimly360KitTests
//
//  The viewport's pixel → ray mapping: a pinhole up to 120°, then a pinhole
//  sliding back from a cylinder that rounds into a sphere — uprights straight
//  in a wide view, stereographic at 300°: the wide and tiny-planet looks 360
//  apps zoom out to. A zoom-out must never zoom the centre back in or narrow
//  the picture, or a pinch wobbles.
//

import Foundation
import Testing
@testable import Trimly360Kit

@Suite("Viewport projection")
struct ViewportProjectionTests {
    private let degree = Double.pi / 180

    private func offAxisDegrees(_ ray: Vec3) -> Double {
        acos(min(max(ray.z, -1), 1)) / degree
    }

    @Test("up to 120 degrees it is the pinhole the views always were")
    func rectilinear() {
        for zoom in [30.0, 60, 90, 110, 120] {
            let projection = ViewportProjection(zoomDegrees: zoom)
            #expect(projection.xi == 0)
            #expect(Approx.equal(projection.halfWidth, tan(zoom * degree / 2), tolerance: 1e-12))
            #expect(Approx.equal(projection.horizontalFOVDegrees, zoom, tolerance: 1e-9))
            for (x, y) in [(0.0, 0.0), (0.3, -0.2), (1.2, 0.7)] {
                let pinhole = SphericalMath.normalized(Vec3(x, y, 1))!
                #expect(Approx.equal(projection.ray(x: x, y: y), pinhole, tolerance: 1e-12))
            }
        }
    }

    @Test("at the widest zoom it is stereographic and shows 300 degrees across")
    func stereographicAtTheWideEnd() {
        let projection = ViewportProjection(zoomDegrees: ViewportProjection.maximumZoomDegrees)
        #expect(projection.xi == 1)
        #expect(Approx.equal(projection.horizontalFOVDegrees, 300, tolerance: 1e-9))
        // Stereographic: a point at radius r on the plane is 2·atan(r) off
        // axis, whichever way from the centre — the planet is round.
        #expect(projection.sphericity == 1)
        for r in [0.1, 1.0, 2.5, 3.7] {
            for turn in [0.0, 37, 90, 200] {
                let ray = projection.ray(x: r * cos(turn * degree), y: r * sin(turn * degree))
                #expect(Approx.equal(offAxisDegrees(ray), 2 * atan(r) / degree, tolerance: 1e-9), "r \(r), \(turn)° round")
            }
        }
    }

    @Test("zooming out never narrows the edges nor zooms the centre in")
    func monotone() {
        var previous = ViewportProjection(zoomDegrees: 30)
        for step in 1...540 {
            let zoom = 30 + Double(step) * 0.5
            let projection = ViewportProjection(zoomDegrees: zoom)
            #expect(projection.horizontalFOVDegrees > previous.horizontalFOVDegrees, "edges at \(zoom)")
            #expect(projection.centreDegreesPerHalfWidth > previous.centreDegreesPerHalfWidth, "centre at \(zoom)")
            #expect(projection.xi >= previous.xi && projection.halfWidth > 0, "at \(zoom)")
            previous = projection
        }
    }

    @Test("zooming out never narrows any part of the frame, whatever its shape")
    func monotoneOverTheFrame() {
        // Each point of a frame (wide, square, tall) looks further off axis
        // as the zoom widens: the surface rounding from cylinder to sphere
        // must not pull the top or a corner back in while the edges go out.
        let grid = stride(from: -1.0, through: 1.0, by: 0.25)
        for aspect in [9.0 / 16, 1, 16.0 / 9] {
            var previous: [Double] = []
            for step in 0...540 {
                let zoom = 30 + Double(step) * 0.5
                let projection = ViewportProjection(zoomDegrees: zoom)
                let angles = grid.flatMap { v in
                    grid.map { u in offAxisDegrees(projection.ray(x: u * projection.halfWidth, y: v * aspect * projection.halfWidth)) }
                }
                if !previous.isEmpty {
                    #expect(zip(previous, angles).allSatisfy { $1 >= $0 - 1e-9 }, "aspect \(aspect), zoom \(zoom)")
                }
                previous = angles
            }
        }
    }

    @Test("a frame wider than 16:9 only shows more: up to 4:1 nothing folds, narrows on a zoom-out or wraps round")
    func widerFrames() throws {
        let grid = stride(from: -1.0, through: 1.0, by: 0.125)
        for (width, height) in [(2, 1), (239, 100), (32, 9), (4, 1)] {
            let aspect = try #require(ReframedAspect(width: width, height: height))
            var previous: [Double] = []
            for step in 0...540 {
                let zoom = 30 + Double(step) * 0.5
                let narrow = ViewportProjection(zoomDegrees: zoom)
                let wide = narrow.scalingHalfWidth(by: aspect.viewportTangentScale)
                // Further out on the plane is further off the axis, all the way
                // to the edge, so no direction is shown twice.
                let across = stride(from: 0.0, through: 1.0, by: 0.05).map {
                    offAxisDegrees(wide.ray(x: $0 * wide.halfWidth, y: 0))
                }
                #expect(zip(across, across.dropFirst()).allSatisfy { $1 > $0 }, "\(aspect.rawValue), zoom \(zoom)")
                #expect(wide.horizontalFOVDegrees > narrow.horizontalFOVDegrees && wide.horizontalFOVDegrees < 360,
                        "\(aspect.rawValue), zoom \(zoom)")
                let angles = grid.flatMap { v in
                    grid.map { u in
                        offAxisDegrees(wide.ray(x: u * wide.halfWidth, y: v * wide.halfWidth / aspect.ratio))
                    }
                }
                #expect(angles.allSatisfy { $0.isFinite && $0 < 180 }, "\(aspect.rawValue), zoom \(zoom)")
                if !previous.isEmpty {
                    #expect(zip(previous, angles).allSatisfy { $1 >= $0 - 1e-9 }, "\(aspect.rawValue), zoom \(zoom)")
                }
                previous = angles
            }
        }
    }

    @Test("the surface is a cylinder where a scene is framed and rounds into a sphere only towards the planet")
    func sphericityRisesLate() {
        var previous = ViewportProjection(zoomDegrees: 30).sphericity
        #expect(previous == 0)
        for step in 1...540 {
            let sphericity = ViewportProjection(zoomDegrees: 30 + Double(step) * 0.5).sphericity
            #expect(sphericity >= previous && sphericity <= 1, "at \(30 + Double(step) * 0.5)")
            previous = sphericity
        }
        #expect(previous == 1)
        // Insta360's own player measured 0.06 ± 0.02 (see `uprightsStayStraight`)
        #expect(ViewportProjection(zoomDegrees: 158).sphericity < 0.15)
        #expect(ViewportProjection(zoomDegrees: 240).sphericity > 0.3)
    }

    @Test("on a cylinder a column of the plane is one longitude and the centre column a pinhole's")
    func cylinder() {
        // Pannini with the pinhole ξ behind the axis: x = sin φ / (cos φ + ξ),
        // y = tan(latitude) / (cos φ + ξ), y down.
        let projection = ViewportProjection(xi: 0.6, halfWidth: 1.2, sphericity: 0)
        for (longitude, latitude) in [(0.0, 30.0), (25, -40), (-60, 10), (75, 35)] {
            let (phi, lat) = (longitude * degree, latitude * degree)
            let ray = projection.ray(x: sin(phi) / (cos(phi) + 0.6), y: -tan(lat) / (cos(phi) + 0.6))
            #expect(Approx.equal(ray, Vec3(cos(lat) * sin(phi), -sin(lat), cos(lat) * cos(phi)), tolerance: 1e-12), "\(longitude), \(latitude)")
        }
    }

    /// How much more the left / right edge of the picture is stretched along
    /// the radius than across it: 1 for a conformal (stereographic) picture,
    /// 1 / cos(edge angle) for a pinhole. Read off `ray` by finite differences,
    /// so it measures what the kernel draws rather than a formula of ξ.
    private func edgeStretch(_ projection: ViewportProjection) -> Double {
        let x = projection.halfWidth, h = 1e-5
        // The chord between two unit rays: their angle, when it is this small
        func angle(_ a: Vec3, _ b: Vec3) -> Double { ((a - b) * (a - b)).sum().squareRoot() }
        let radial = angle(projection.ray(x: x - h, y: 0), projection.ray(x: x + h, y: 0))
        let tangential = angle(projection.ray(x: x, y: -h), projection.ray(x: x, y: h))
        return tangential / radial
    }

    @Test("past 120 degrees the zoom is still the horizontal field of view")
    func zoomIsTheFieldOfView() {
        for zoom in [121.0, 150, 185, 240, 299] {
            #expect(Approx.equal(ViewportProjection(zoomDegrees: zoom).horizontalFOVDegrees, zoom, tolerance: 1e-9), "zoom \(zoom)")
        }
    }

    @Test("widening past the pinhole only relaxes the stretch of the edges")
    func edgesAreNeverStretchedMoreThanThePinholeDid() {
        // A pinhole at 120° stretches its edges 2× along the radius; a fisheye
        // that stretches them more than that flattens what stands at the edge
        // (a building's corner reads as one flat wall).
        var previous = edgeStretch(ViewportProjection(zoomDegrees: ViewportProjection.rectilinearLimitDegrees))
        #expect(Approx.equal(previous, 2, tolerance: 1e-4))
        for step in 1...360 {
            let zoom = ViewportProjection.rectilinearLimitDegrees + Double(step) * 0.5
            let stretch = edgeStretch(ViewportProjection(zoomDegrees: zoom))
            #expect(stretch <= previous + 1e-6, "edge stretch grew at \(zoom): \(previous) → \(stretch)")
            previous = stretch
        }
        #expect(Approx.equal(previous, 1, tolerance: 1e-4), "stereographic at the wide end")
    }

    @Test("a 185 degree view is as fisheye as Insta360's own player draws it")
    func matchesTheMeasuredReference() {
        // Fitted to its picture of a frame at ≈ 185° across: ξ = 0.64 … 0.85.
        // (A sphere's ξ; for the surface see `uprightsStayStraight`.)
        let projection = ViewportProjection(zoomDegrees: 185)
        #expect(projection.xi > 0.64 && projection.xi < 0.85)
    }

    /// How far round the view's vertical axis a ray looks, in degrees.
    private func longitudeDegrees(_ ray: Vec3) -> Double {
        atan2(ray.x, ray.z) / degree
    }

    /// How many degrees of longitude a column of a 16:9 picture wanders over,
    /// `fraction` of the way from the centre to the right edge. A pillar is
    /// one longitude: 0 draws it straight, anything else bends it.
    private func columnBend(_ projection: ViewportProjection, at fraction: Double) -> Double {
        let top = projection.halfWidth * 9 / 16
        let longitudes = stride(from: -1.0, through: 1.0, by: 0.25).map {
            longitudeDegrees(projection.ray(x: fraction * projection.halfWidth, y: $0 * top))
        }
        return (longitudes.max() ?? 0) - (longitudes.min() ?? 0)
    }

    @Test("a wide view keeps what stands upright straight, as Insta360's own player does")
    func uprightsStayStraight() {
        // Its picture of 158° across is a cylinder's (Pannini) — ξ = 0.61 ±
        // 0.01, sphericity 0.06 ± 0.02 — and a sphere's doubles the residual. A
        // sphere's picture bends a pillar by 4° … 7° of longitude here.
        for zoom in [140.0, 158, 163] {
            let projection = ViewportProjection(zoomDegrees: zoom)
            for fraction in [0.4, 0.7, 0.9] {
                #expect(columnBend(projection, at: fraction) < 1, "zoom \(zoom), \(fraction) of the way to the edge")
            }
        }
    }

    @Test("it is continuous where the pinhole hands over")
    func continuousAtTheHandover() {
        let below = ViewportProjection(zoomDegrees: ViewportProjection.rectilinearLimitDegrees)
        let above = ViewportProjection(zoomDegrees: ViewportProjection.rectilinearLimitDegrees + 1e-6)
        #expect(Approx.equal(below.halfWidth, above.halfWidth, tolerance: 1e-6))
        #expect(Approx.equal(below.xi, above.xi, tolerance: 1e-6))
    }

    @Test("every point of the plane, corners included, has a unit ray")
    func unitRaysEverywhere() {
        for zoom in [30.0, 120, 150, 200, 260, 300] {
            let projection = ViewportProjection(zoomDegrees: zoom)
            // The corner of a 16:9 frame, and far beyond it
            for (x, y) in [(projection.halfWidth, projection.halfWidth * 9 / 16), (-50.0, 30.0), (0.0, 0.0)] {
                let ray = projection.ray(x: x, y: y)
                #expect(ray.x.isFinite && ray.y.isFinite && ray.z.isFinite, "zoom \(zoom) at (\(x), \(y))")
                #expect(Approx.equal((ray * ray).sum(), 1, tolerance: 1e-9), "zoom \(zoom) at (\(x), \(y))")
            }
            #expect(Approx.equal(projection.ray(x: 0, y: 0), Vec3(0, 0, 1), tolerance: 1e-12))
        }
    }

    @Test("the zoom is clamped, nonsense falls back to the default")
    func clamped() {
        #expect(ViewportProjection(zoomDegrees: 1000) == ViewportProjection(zoomDegrees: ViewportProjection.maximumZoomDegrees))
        #expect(ViewportProjection(zoomDegrees: 0) == ViewportProjection(zoomDegrees: 1))
        #expect(ViewportProjection(zoomDegrees: .nan) == ViewportProjection(zoomDegrees: SphericalView.defaultFOV))
    }

    @Test("a narrower frame keeps the projection and narrows the plane: the centre of the same picture")
    func scaledHalfWidth() {
        let wide = ViewportProjection(zoomDegrees: 240)
        let narrowed = wide.scalingHalfWidth(by: 0.25)
        #expect(narrowed.xi == wide.xi && narrowed.sphericity == wide.sphericity)
        #expect(Approx.equal(narrowed.halfWidth, wide.halfWidth * 0.25, tolerance: 1e-12))
        // The same plane point looks the same way
        #expect(narrowed.ray(x: 0.4, y: 0.1) == wide.ray(x: 0.4, y: 0.1))
        #expect(wide.scalingHalfWidth(by: 0) == wide)
        #expect(wide.scalingHalfWidth(by: .infinity) == wide)
    }

    @Test("viewport rays follow the projection: a 300 degree viewport's left edge looks 150 degrees left")
    func viewportDirection() {
        let projection = ViewportProjection(zoomDegrees: 300)
        let left = SphericalMath.viewportDirection(i: 0, j: 50, width: 1000, height: 101, projection: projection)
        let angle = atan2(left.x, left.z) / degree
        #expect(angle < -149 && angle > -150.5)
        // Rectilinear views match the FOV form exactly
        let pinhole = ViewportProjection(zoomDegrees: 90)
        #expect(
            SphericalMath.viewportDirection(i: 7, j: 3, width: 100, height: 50, projection: pinhole)
                == SphericalMath.viewportDirection(i: 7, j: 3, width: 100, height: 50, horizontalFOVDegrees: 90)
        )
    }

    @Test("viewport rays span the horizontal FOV, y down, centre straight ahead")
    func viewportDirections() {
        let centre = SphericalMath.viewportDirection(i: 50, j: 25, width: 100, height: 50, horizontalFOVDegrees: 90)
        #expect(abs(centre.x) < 0.02 && abs(centre.y) < 0.02 && centre.z > 0.999)
        // The left edge of a 90 degree viewport is 45 degrees to the left
        let left = SphericalMath.viewportDirection(i: 0, j: 25, width: 100, height: 50, horizontalFOVDegrees: 90)
        #expect(Approx.equal(atan2(left.x, left.z) / degree, -44.55, tolerance: 0.5))
        // The top row looks up: negative y in the view frame
        let top = SphericalMath.viewportDirection(i: 50, j: 0, width: 100, height: 50, horizontalFOVDegrees: 90)
        #expect(top.y < 0 && abs(top.x) < 0.02)
        // A wider viewport, same height, sees more sideways but not more up
        let wide = SphericalMath.viewportDirection(i: 0, j: 25, width: 200, height: 50, horizontalFOVDegrees: 120)
        #expect(atan2(wide.x, wide.z) / degree < -59)
        let wideTop = SphericalMath.viewportDirection(i: 100, j: 0, width: 200, height: 50, horizontalFOVDegrees: 120)
        #expect(Approx.equal(atan2(-wideTop.y, wideTop.z) / degree, atan(tan(60 * degree) / 4) / degree, tolerance: 1.5))
    }
}
