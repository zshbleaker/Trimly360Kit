//
//  SphericalView.swift
//  Trimly360Kit
//
//  Where someone looks on the sphere: yaw about the vertical axis, pitch above
//  the horizon, horizontal field of view, all in degrees. The rotation it stands
//  for is `Ry(yaw) · Rx(pitch)` in the view frame (x right, y down, z forward),
//  multiplied on the right of every lens matrix: `viewToLens_i · rotation`.
//  There is no roll.
//
//  Three numbers and nothing else, so a view stored and decoded is equal to the
//  one that was written: how a frame of another aspect narrows the plane is a
//  render input (`SphericalOutputProjection`), not a field.
//
//  A view over time is a `SphericalViewPath`. The gesture arithmetic is here so
//  that every platform's gestures share one conversion.
//

import Foundation

/// Where someone looks on the sphere, and how wide.
///
/// The angles are relative to the levelled front of the video
/// (``SphericalGeometry/viewToInputs``). Values outside of their range are
/// allowed; ``normalized`` brings them into it, and everything that draws or
/// stores a view does so first.
///
/// The encoded form is stable: `yawDegrees`, `pitchDegrees`, `fovDegrees`, each
/// optional when decoding.
public nonisolated struct SphericalView: Hashable, Sendable {
    /// Degrees about the vertical axis, −180 … 180, positive to the right.
    public var yawDegrees: Double = 0
    /// Degrees above the horizon, −90 … 90, positive up.
    public var pitchDegrees: Double = 0
    /// The zoom, within ``fovRange``: the horizontal field of view in degrees.
    /// Up to 120° it is a pinhole's; beyond, a wide view that
    /// keeps uprights straight and rounds into the stereographic at 300°, the
    /// tiny planet when looking straight down.
    public var fovDegrees: Double = 90

    /// The fields of view a view can have, in degrees.
    public static let fovRange = 30.0...ViewportProjection.maximumZoomDegrees
    /// The field of view of a view that does not say, in degrees.
    public static let defaultFOV = 90.0

    /// A view; without arguments, straight ahead.
    public init(yawDegrees: Double = 0, pitchDegrees: Double = 0, fovDegrees: Double = defaultFOV) {
        self.yawDegrees = yawDegrees
        self.pitchDegrees = pitchDegrees
        self.fovDegrees = fovDegrees
    }

    // MARK: - Presets

    /// Straight ahead.
    public static let front = SphericalView()
    /// Straight back.
    public static let back = SphericalView(yawDegrees: 180)
    /// A quarter turn to the left.
    public static let left = SphericalView(yawDegrees: -90)
    /// A quarter turn to the right.
    public static let right = SphericalView(yawDegrees: 90)
    /// Straight up.
    public static let up = SphericalView(pitchDegrees: 90)
    /// Straight down.
    public static let down = SphericalView(pitchDegrees: -90)
    /// Front, back, left, right, up, down.
    public static let presets: [SphericalView] = [front, back, left, right, up, down]

    /// Four level directions that together see what is around the camera, for
    /// recognising people or text in frames a model understands: front, right,
    /// back, left at 100°. Neighbours overlap by 10°. Rendered into square
    /// frames each also reaches ±50° up and down, where a 16:9 frame reaches
    /// ±34°.
    public static let analysisDirections: [SphericalView] = [0.0, 90, 180, -90].map {
        SphericalView(yawDegrees: $0, pitchDegrees: 0, fovDegrees: analysisFOV)
    }
    static let analysisFOV = 100.0

    // MARK: - Values

    /// The same view with the yaw wrapped into (−180, 180], the pitch and
    /// the FOV clamped, and a non-finite number replaced by its default.
    public var normalized: SphericalView {
        var yaw = yawDegrees.isFinite ? yawDegrees : 0
        yaw = yaw.truncatingRemainder(dividingBy: 360)
        if yaw > 180 { yaw -= 360 }
        if yaw <= -180 { yaw += 360 }
        let pitch = pitchDegrees.isFinite ? min(max(pitchDegrees, -90), 90) : 0
        let fov = fovDegrees.isFinite ? min(max(fovDegrees, Self.fovRange.lowerBound), Self.fovRange.upperBound) : Self.defaultFOV
        return SphericalView(yawDegrees: yaw, pitchDegrees: pitch, fovDegrees: fov)
    }

    /// Where the middle of the picture looks: a unit vector of the view frame
    /// (x right, y down, z forward), which is what
    /// ``SphericalSampler/samples(for:)`` takes. The field of view does not change
    /// it. Like everything that draws a view, it uses ``normalized``.
    public var direction: Vec3 {
        normalized.rotation.apply(Vec3(0, 0, 1))
    }

    /// How this view's pixels map to rays: its zoom's projection. A frame of
    /// another aspect narrows the plane — `ViewportProjection.scalingHalfWidth`,
    /// by a scale the render passes beside the view
    /// (`SphericalOutputProjection.viewport(_:halfWidthScale:)`), never part of it.
    var projection: ViewportProjection {
        ViewportProjection(zoomDegrees: fovDegrees)
    }

    /// The rotation from the viewport's frame to the levelled view frame:
    /// `Ry(yaw) · Rx(pitch)`, multiplied on the right of every lens matrix.
    var rotation: Mat3 {
        let degree = SphericalMath.degree
        return Mat3.rotationY(yawDegrees * degree) * Mat3.rotationX(pitchDegrees * degree)
    }

    // MARK: - Gestures

    /// The view turned by a step, as an arrow key does, normalized: the yaw wraps
    /// round and the pitch stops at the poles. A step that is not finite turns
    /// nothing.
    ///
    /// - Parameters:
    ///   - yaw: Degrees to the right.
    ///   - pitch: Degrees up.
    public func turned(yaw: Double, pitch: Double) -> SphericalView {
        guard yaw.isFinite, pitch.isFinite else { return self }
        return SphericalView(
            yawDegrees: yawDegrees + yaw,
            pitchDegrees: pitchDegrees + pitch,
            fovDegrees: fovDegrees
        ).normalized
    }

    /// The view after a drag of (dx, dy) pixels over a viewport
    /// `viewportWidth` pixels wide: the picture follows the finger, so the
    /// view turns the other way, pixels to degrees by the FOV over the width
    /// (`Δyaw = −dx · fov / W`, `Δpitch = dy · fov / W`). A degenerate
    /// viewport moves nothing.
    func dragged(dx: Double, dy: Double, viewportWidth: Double) -> SphericalView {
        guard viewportWidth > 0, viewportWidth.isFinite, dx.isFinite, dy.isFinite else { return self }
        let perPixel = fovDegrees / viewportWidth
        return SphericalView(yawDegrees: yawDegrees - dx * perPixel, pitchDegrees: pitchDegrees + dy * perPixel, fovDegrees: fovDegrees).normalized
    }

    /// The view after a pinch of `scale` (2 = twice as close): the FOV
    /// divided by the scale and clamped. A non-positive scale is ignored.
    func zoomed(by scale: Double) -> SphericalView {
        guard scale > 0, scale.isFinite else { return self }
        return SphericalView(yawDegrees: yawDegrees, pitchDegrees: pitchDegrees, fovDegrees: fovDegrees / scale).normalized
    }
}

nonisolated extension SphericalView: Codable {
    private enum CodingKeys: String, CodingKey {
        case yawDegrees, pitchDegrees, fovDegrees
    }

    /// Missing keys take their defaults, so a record written before a field
    /// existed still decodes.
    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            yawDegrees: try container.decodeIfPresent(Double.self, forKey: .yawDegrees) ?? 0,
            pitchDegrees: try container.decodeIfPresent(Double.self, forKey: .pitchDegrees) ?? 0,
            fovDegrees: try container.decodeIfPresent(Double.self, forKey: .fovDegrees) ?? Self.defaultFOV
        )
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(yawDegrees, forKey: .yawDegrees)
        try container.encode(pitchDegrees, forKey: .pitchDegrees)
        try container.encode(fovDegrees, forKey: .fovDegrees)
    }
}
