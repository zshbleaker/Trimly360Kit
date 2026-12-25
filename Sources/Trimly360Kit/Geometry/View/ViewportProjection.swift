//
//  ViewportProjection.swift
//  Trimly360Kit
//
//  How a viewport's image plane maps to rays: a pinhole whose centre has slid
//  back by ξ from the centre of a surface the world is painted on. ξ = 0 is
//  rectilinear, the view of every zoom up to 120°.
//  Past it the surface matters, and `sphericity` says which it is:
//
//  - 0, a cylinder standing on the view's vertical axis: the Pannini
//    projection. A plane column is one longitude, so what stands upright — a
//    pillar, a door frame at the edge of the picture — is drawn straight, as
//    are the lines that run to the centre. The wide view of a street.
//  - 1, a sphere: the unified camera model (Geyer & Daniilidis; the same ξ as
//    the Mei lens model), the same in every direction about the axis. With
//    ξ = 1 it is stereographic — and, looking straight down, tiny planet,
//    which a cylinder cannot draw: it never sees past its own poles.
//
//  Between them the surface is the spheroid x² + s·y² + z² = 1, and the ray of
//  a plane point is the sphere's with y² weighed by s (`ray(x:y:)`). On the
//  horizontal line through the centre s does nothing, so everything said of
//  the edges below holds whatever the surface.
//
//  The zoom is the horizontal FOV over the whole range. Past 120° ξ rises
//  early — 1 − (1 − t)³, t the way from 120° to 300° — and the plane's half
//  width is whatever puts the edges half the zoom off axis. Early, because a
//  wide view with a small ξ stretches its edges along the radius (by
//  (1 + ξ cos θ) / (cos θ + ξ) at θ off axis: 2× for the pinhole at 120°) and
//  what stands there reads flat, a building's corner as one wall. A curve
//  that eased ξ in slowly (0.30 at 185°) stretched them 2.4×. The stretch now
//  only falls as the zoom widens, from the pinhole's 2 to the stereographic 1.
//
//  The sphericity rises late — t² — so the views people frame a scene in are
//  a cylinder's and only the widest round into the planet. The wide view of
//  Insta360's own player, measured from a picture of it 158° across, is
//  ξ = 0.61 ± 0.01 on a surface of sphericity 0.06 ± 0.02; fitting a sphere to
//  it doubles the residual. This curve gives 0.51 and 0.04 there. A sphere at
//  that zoom bends a pillar two fifths of the way out by 7° of longitude over
//  the height of a 16:9 frame.
//
//  Zooming out must still only widen the picture and only shrink the centre
//  (`horizontalFOVDegrees`, `centreDegreesPerHalfWidth`, and every point of
//  the frame in `ViewportProjectionTests`), or a pinch wobbles: raising ξ at
//  a fixed edge angle zooms the centre back in, so ξ may not rise faster than
//  the widening edge pays for. The cube is about as early as that allows at
//  120° (an exponent of 3.6 stalls the centre there); a smoothstep over the
//  edge angle breaks it from 238° to 263°. Rounding the surface only widens
//  what the top and the bottom see, so the sphericity is free to rise as it
//  likes. The half width itself dips after 120° (1.73 → 1.40 at 164°) before
//  it grows to tan 75°: nothing may assume it is monotone.
//
//  The kernel (`sphericalOutputDirection` in `SphericalKernel.swift`) is a
//  transcription of `ray(x:y:)`; change one, change the other.
//

import Foundation

nonisolated struct ViewportProjection: Hashable, Sendable {
    /// How far the pinhole has slid back: 0 rectilinear … 1 stereographic
    /// (on a sphere) or Pannini's full compression (on a cylinder).
    let xi: Double
    /// Half the width of the image plane at unit distance — tan(FOV / 2) for
    /// a pinhole. The plane's height follows the frame's aspect.
    let halfWidth: Double
    /// The surface the pinhole looks at: 0 a cylinder about the vertical axis,
    /// which keeps uprights straight … 1 a sphere. Nothing to a pinhole.
    let sphericity: Double

    /// The widest zoom that is still a pinhole.
    static let rectilinearLimitDegrees = 120.0
    /// The widest zoom: stereographic, 300° from edge to edge.
    static let maximumZoomDegrees = 300.0

    init(xi: Double, halfWidth: Double, sphericity: Double) {
        self.xi = xi
        self.halfWidth = halfWidth
        self.sphericity = sphericity
    }

    /// The projection of a view zoomed to `zoomDegrees` (`SphericalView.fovDegrees`),
    /// clamped to 1 … `maximumZoomDegrees`; a non-finite zoom is the default.
    init(zoomDegrees: Double) {
        let degree = SphericalMath.degree
        let zoom = zoomDegrees.isFinite ? min(max(zoomDegrees, 1), Self.maximumZoomDegrees) : SphericalView.defaultFOV
        let limit = Self.rectilinearLimitDegrees
        guard zoom > limit else {
            self.init(xi: 0, halfWidth: tan(zoom * degree / 2), sphericity: 0)
            return
        }
        let t = (zoom - limit) / (Self.maximumZoomDegrees - limit)
        let xi = 1 - pow(1 - t, Self.fisheyeEaseExponent)
        // The plane point of a ray θ off axis is sin θ / (cos θ + ξ): the half
        // width that puts the edge half the zoom off axis. The denominator
        // stays positive — ξ outruns −cos θ all the way to tan 75° at 300°.
        let edge = zoom * degree / 2
        self.init(xi: xi, halfWidth: sin(edge) / (cos(edge) + xi), sphericity: pow(t, Self.sphericityEaseExponent))
    }

    /// How early ξ rises past the pinhole: ξ = 1 − (1 − t)ⁿ. See the header.
    private static let fisheyeEaseExponent = 3.0
    /// How late the cylinder rounds into the sphere: sphericity = tⁿ.
    private static let sphericityEaseExponent = 2.0

    /// The same projection with the plane's half width scaled by `scale` —
    /// this picture in a frame of another shape: below 1 its centre in a
    /// narrower one, above 1 more to both sides in a wider one. A scale that is
    /// not a positive number leaves it as it is.
    func scalingHalfWidth(by scale: Double) -> ViewportProjection {
        guard scale > 0, scale.isFinite, scale != 1 else { return self }
        return ViewportProjection(xi: xi, halfWidth: halfWidth * scale, sphericity: sphericity)
    }

    /// The unit ray through the plane point (x, y), y down, in the view frame
    /// before the user's rotation: from the pinhole at (0, 0, −ξ) through the
    /// plane to the surface x² + s·y² + z² = 1, and from the centre to where
    /// it lands. Defined on the whole plane for ξ ≤ 1: far out, a
    /// stereographic ray approaches the point behind the viewer.
    func ray(x: Double, y: Double) -> Vec3 {
        let r2 = x * x + sphericity * y * y
        let f = (xi + (1 + (1 - xi * xi) * r2).squareRoot()) / (r2 + 1)
        return SphericalMath.normalized(Vec3(f * x, f * y, f - xi)) ?? Vec3(0, 0, 1)
    }

    /// The angle, in degrees, between the left and the right edge.
    var horizontalFOVDegrees: Double {
        2 * SphericalMath.offAxisDegrees(ray(x: halfWidth, y: 0))
    }

    /// How far the half width would reach at the centre's scale, in degrees:
    /// what a pinch feels, as the edge angle is what it shows.
    var centreDegreesPerHalfWidth: Double {
        // At the centre, a unit of the plane is (1 + ξ) radians.
        halfWidth * (1 + xi) / SphericalMath.degree
    }
}

nonisolated extension SphericalMath {
    /// The unit ray through the centre of pixel (i, j) of a `width` × `height`
    /// viewport seen through `projection`: square pixels, the top row looking
    /// up (−y) — the view frame before the user's rotation is applied.
    static func viewportDirection(i: Int, j: Int, width: Int, height: Int, projection: ViewportProjection) -> Vec3 {
        let x = (2 * (Double(i) + 0.5) / Double(width) - 1) * projection.halfWidth
        let y = (2 * (Double(j) + 0.5) / Double(height) - 1) * projection.halfWidth * Double(height) / Double(width)
        return projection.ray(x: x, y: y)
    }

    /// The same for a view zoomed to `horizontalFOVDegrees` (a pinhole up to
    /// 120°, `ViewportProjection(zoomDegrees:)`).
    static func viewportDirection(i: Int, j: Int, width: Int, height: Int, horizontalFOVDegrees: Double) -> Vec3 {
        viewportDirection(i: i, j: j, width: width, height: height, projection: ViewportProjection(zoomDegrees: horizontalFOVDegrees))
    }
}
