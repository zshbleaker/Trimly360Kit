//
//  SphericalImmersiveLook.swift
//  Trimly360Kit
//
//  Where the viewer stands in a 360° picture that surrounds them, and which
//  way it is turned (visionOS). Turning the head needs nothing from here: the
//  system draws the sphere from wherever the eyes are. These are the two
//  things a gesture changes.
//
//  **Zoom.** The eye's field of view is the display's, so a picture cannot be
//  magnified by narrowing it. Instead the eye moves toward what the pinch
//  points at, inside the sphere: from `t` away to `t / scale`, along the line
//  of sight, so that point stays exactly where it was seen and everything
//  around it grows by `scale`. The world then holds still again — the zoom
//  belongs to a place in it, not to the head. Anchored to the head instead,
//  the magnified picture would sweep past at several times the head's speed,
//  which is how to make a viewer ill. The sphere is so large that the two
//  eyes stay one point in it: no depth appears.
//
//  **Turn.** A drag turns sphere and eye together about the viewer, so the
//  picture turns rigidly, zoomed or not. Only about the vertical: the horizon
//  stays level.
//
//  Neither is an edit. The look lives for one immersion and is never written
//  to a clip or a file, and a clip's recorded motion is not played here: the
//  world moving while the head is still is the same illness.
//
//  Scene frame (RealityKit's): x right, y up, −z ahead. Lengths are in sphere
//  radii. Pure: Foundation only.
//

import Foundation

/// Where a viewer stands in a 360° picture that surrounds them, and how it is turned.
///
/// Draw the sphere (``SphericalImmersiveMesh``) turned by ``yaw`` about +y and moved by
/// −``eye`` times its radius. A gesture gives a new value from the one it started with:
/// ``zoomed(by:toward:)`` for a pinch, ``turned(from:to:)`` for a drag.
///
/// Directions and places are in RealityKit's frame: x right, y up, −z ahead.
public nonisolated struct SphericalImmersiveLook: Hashable, Sendable {
    /// How close the eye may come: at 4 it is a quarter of the radius away
    /// from the picture, and a source of 20 px per degree shows 5.
    static let maximumMagnification = 4.0
    /// One press of a zoom button: four go from one end to the other.
    public static let zoomStep = 1.5

    /// Radians the sphere is turned about +y: the longitude it shows straight ahead.
    public private(set) var yaw: Double
    /// Where the viewer is, from the sphere's centre, in radii.
    public private(set) var eye = Vec3(0, 0, 0)
    private let homeYaw: Double

    /// Facing `view`'s heading, level: its pitch, zoom and any motion stay in
    /// the window.
    public init(facing view: SphericalView) {
        yaw = view.normalized.yawDegrees * SphericalMath.degree
        homeYaw = yaw
    }

    /// 1 at true size: the sphere's radius over the distance to the nearest
    /// part of it.
    public var magnification: Double { 1 / (1 - Self.length(eye)) }

    /// Whether the picture is larger than at true size.
    public var canZoomOut: Bool { eye != Vec3(0, 0, 0) }

    /// Whether this is the look it opened with.
    public var isAtRest: Bool { self == reset() }

    /// The opening heading, at true size.
    public func reset() -> SphericalImmersiveLook {
        var look = self
        look.yaw = homeYaw
        look.eye = Vec3(0, 0, 0)
        return look
    }

    /// A pinch of `scale` since `self`, pointing along `direction` from the
    /// viewer. Pinching out retraces the way to the centre, wherever it
    /// points, so it always ends at the picture's true size.
    public func zoomed(by scale: Double, toward direction: Vec3) -> SphericalImmersiveLook {
        guard scale.isFinite, scale > 0, let g = SphericalMath.normalized(direction) else { return self }
        var look = self
        let away = Self.length(eye)
        if scale >= 1 {
            let along = (eye * g).sum()
            let distance = -along + (along * along + 1 - away * away).squareRoot()
            let nearest = 1 - 1 / Self.maximumMagnification
            let limit = -along + max(0, along * along + nearest * nearest - away * away).squareRoot()
            let step = min(distance * (1 - 1 / scale), max(0, limit))
            guard step > 0 else { return self }
            look.eye = eye + step * g
        } else {
            let kept = 1 - 1 / max(1, magnification * scale)
            look.eye = away > 0 && kept > 0 ? eye * (kept / away) : Vec3(0, 0, 0)
        }
        return look
    }

    /// A drag since `self` that started along `start` and is now along `end`:
    /// what was under the hand follows it round the vertical. Near the zenith
    /// and the nadir a direction has no bearing to follow.
    public func turned(from start: Vec3, to end: Vec3) -> SphericalImmersiveLook {
        guard let from = Self.bearing(start), let to = Self.bearing(end) else { return self }
        var delta = (from - to).remainder(dividingBy: 2 * .pi)
        if !delta.isFinite { delta = 0 }
        var look = self
        look.yaw = yaw + delta
        look.eye = Self.turn(eye, by: delta)
        return look
    }

    /// The point of the sphere that holds the picture's `longitude` and
    /// `latitude` (radians), from its centre.
    func direction(ofContentAt longitude: Double, latitude: Double) -> Vec3 {
        let view = SphericalMath.viewDirection(lon: longitude, lat: latitude)
        return Self.turn(Vec3(view.x, -view.y, -view.z), by: yaw)
    }

    /// The picture's longitude (radians) seen along `direction`.
    func contentLongitude(seenAlong direction: Vec3) -> Double {
        guard let g = SphericalMath.normalized(direction) else { return 0 }
        let along = (eye * g).sum()
        let point = eye + (-along + (along * along + 1 - (eye * eye).sum()).squareRoot()) * g
        let base = Self.turn(point, by: -yaw)
        return atan2(base.x, -base.z)
    }

    /// Radians to the right of straight ahead.
    private static func bearing(_ direction: Vec3) -> Double? {
        guard let unit = SphericalMath.normalized(direction), unit.x * unit.x + unit.z * unit.z > 0.04 else { return nil }
        return atan2(unit.x, -unit.z)
    }

    private static func turn(_ v: Vec3, by radians: Double) -> Vec3 {
        Mat3.rotationY(radians).apply(v)
    }

    private static func length(_ v: Vec3) -> Double { (v * v).sum().squareRoot() }
}
