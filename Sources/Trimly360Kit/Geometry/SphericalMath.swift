//
//  SphericalMath.swift
//  Trimly360Kit
//
//  The frames and conventions of the library, as raw360-formats
//  `docs/stitching-math.md` sets them out (MIT, see THIRD_PARTY_NOTICES.md).
//  Everything that reads or draws a 360° picture uses these and nothing else:
//
//  - **View frame**: x right, y down, z forward. The centre column of an
//    equirectangular picture looks along +z.
//  - **Output pixel** (i, j) of a W × H equirectangular picture:
//    `lon = ((i+0.5)/W·2−1)·π`, `lat = π/2 − (j+0.5)/H·π`, direction
//    `(cos lat sin lon, −sin lat, cos lat cos lon)`.
//  - **Pixels** are continuous coordinates from the top-left corner, pixel
//    (i, j) covers [i, i+1) × [j, j+1), its centre at (i+0.5, j+0.5). Bilinear
//    sampling subtracts 0.5.
//  - **Lens frame**: x along the columns of the lens picture, y along its
//    rows, z its optical axis.
//  - Matrices are row-major; `m.apply(v)` is `m · v` with `v` a column.
//
//  Pure logic, on every platform.
//

import Foundation

/// A direction, or a point, in three dimensions. In the view frame x is right,
/// y down and z forward.
public typealias Vec3 = SIMD3<Double>

/// A point of the calibration canvas, in pixels.
typealias CanvasPoint = SIMD2<Double>

/// The view frame's directions and angles, in the conventions of the library:
/// x right, y down, z forward; longitude 0 straight ahead and growing to the
/// right, latitude growing upwards.
nonisolated enum SphericalMath {
    /// One degree in radians.
    static let degree = Double.pi / 180

    /// `v` made unit long; nil when it is too short, or not finite, to have a
    /// direction.
    static func normalized(_ v: Vec3) -> Vec3? {
        let length = (v * v).sum().squareRoot()
        guard length.isFinite, length >= 1e-9 else { return nil }
        return v / length
    }

    /// 0 below `edge0`, 1 above `edge1`, a smooth S between.
    static func smoothstep(_ edge0: Double, _ edge1: Double, _ x: Double) -> Double {
        let t = min(max((x - edge0) / (edge1 - edge0), 0), 1)
        return t * t * (3 - 2 * t)
    }

    /// The longitude and the latitude, in radians, of the centre of pixel
    /// (i, j) of an equirectangular picture of `width` × `height` pixels:
    /// longitude 0 in the middle column, latitude π/2 at the top.
    static func equirectAngles(i: Int, j: Int, width: Int, height: Int) -> (lon: Double, lat: Double) {
        (
            lon: ((Double(i) + 0.5) / Double(width) * 2 - 1) * .pi,
            lat: .pi / 2 - (Double(j) + 0.5) / Double(height) * .pi
        )
    }

    /// The unit direction in the view frame of longitude `lon` and latitude
    /// `lat`, in radians: `(cos lat · sin lon, −sin lat, cos lat · cos lon)`.
    static func viewDirection(lon: Double, lat: Double) -> Vec3 {
        Vec3(cos(lat) * sin(lon), -sin(lat), cos(lat) * cos(lon))
    }

    /// The longitude and the latitude, in radians, of a direction of the view
    /// frame (unit or not): the inverse of `viewDirection`.
    static func lonLat(of direction: Vec3) -> (lon: Double, lat: Double) {
        let length = (direction * direction).sum().squareRoot()
        guard length > 0 else { return (0, 0) }
        return (lon: atan2(direction.x, direction.z), lat: asin(min(max(-direction.y / length, -1), 1)))
    }

    /// The view direction of the centre of pixel (i, j) of an equirectangular
    /// picture of `width` × `height` pixels.
    static func directionForEquirect(i: Int, j: Int, width: Int, height: Int) -> Vec3 {
        let (lon, lat) = equirectAngles(i: i, j: j, width: width, height: height)
        return viewDirection(lon: lon, lat: lat)
    }

    /// The angle, in degrees, between the unit direction `d` of a lens frame
    /// and the optical axis of the lens, its z axis.
    static func offAxisDegrees(_ d: Vec3) -> Double {
        acos(min(max(d.z, -1), 1)) / degree
    }
}
