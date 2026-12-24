//
//  LensCalibration.swift
//  Trimly360Kit
//
//  What a dual fisheye frame needs to be drawn on a sphere: the two lenses
//  (intrinsics in canvas pixels, pose in degrees), the calibration canvas
//  (one area per lens, side by side), the part of each area the video frames
//  show, the direction of gravity in the body frame that levels the picture,
//  and the angles the lenses are read and blended at. After raw360-formats
//  `lib/src/dual_fisheye_calibration.dart` (MIT, see THIRD_PARTY_NOTICES.md).
//
//  Canvas pixels, not frame pixels: a calibration is per camera unit and the
//  same for every file it records, whatever the frame size; `frameRect(ofLens:)`
//  is the one place that says where the frame of a lens sits on the canvas,
//  and the samplers map that rect onto the whole texture of the lens.
//

import Foundation

/// The projection a calibration's lenses follow. Which fields of ``Lens`` have
/// a meaning depends on it.
///
/// Below, `d` is a unit direction in the lens frame, θ its angle off the
/// optical axis in radians, and (x, y) the resulting point of the canvas.
public nonisolated enum LensModel: String, Codable, Hashable, Sendable {
    /// The unified camera model of Mei (Insta360 V3 and V6 strings). With
    /// `m = (d.x, d.y) / (d.z + xi)` and `r² = |m|²`:
    ///
    /// `m′.x = m.x·(1 + k1·r² + … + k5·r¹⁰) + 2·p1·m.x·m.y + p2·(r² + 2·m.x²)`,
    /// `m′.y = m.y·(1 + k1·r² + … + k5·r¹⁰) + p1·(r² + 2·m.y²) + 2·p2·m.x·m.y`,
    /// `x = fx·m′.x + cx`, `y = fy·m′.y + cy`.
    case mei
    /// A plain equidistant fisheye (Insta360 V1 strings): the distance from
    /// (cx, cy) is `radius` · θ / 100°, in the direction of (d.x, d.y).
    case equidistant
    /// The polynomial fisheye of Kannala and Brandt (DJI Osmo 360): the
    /// distance from (cx, cy) is `θ·(1 + k1·θ² + … + k5·θ¹⁰)` times `fx` along x
    /// and `fy` along y, in the direction of (d.x, d.y).
    case kannalaBrandt
}

/// Where a calibration came from.
public nonisolated enum CalibrationSource: String, Codable, Hashable, Sendable {
    /// The file's own metadata.
    case file
    /// Another file of the same camera, through a
    /// ``SphericalCameraCalibrationStore``.
    case cachedSerial
    /// Typical values of a camera model, not of this camera: the seams can be
    /// off by a few pixels. The model is an assumption, not something read from
    /// the file.
    case nominal
}

/// Where the direction of gravity that levels a picture came from.
public nonisolated enum GravitySource: String, Codable, Hashable, Sendable {
    /// The camera's motion sensors.
    case imu
    /// Nothing in the file: the camera is taken as upright.
    case none
}

/// One lens of a dual fisheye camera: intrinsics in pixels of the calibration
/// canvas, pose in degrees. ``LensModel`` says how they are used.
///
/// A nil parameter is one the lens model does not have. It is not zero.
public nonisolated struct Lens: Codable, Hashable, Sendable {
    /// The optical centre on the canvas, from its left edge. The second lens's
    /// is in the second area (``LensCalibration/areaWidth``).
    public internal(set) var cx: Double
    /// The optical centre on the canvas, from its top edge.
    public internal(set) var cy: Double
    /// The pose as the calibration writes it, in degrees, by the camera maker's
    /// own convention. For information: use ``SphericalGeometry/viewToInputs``,
    /// which has it applied, instead of building a rotation from it.
    public internal(set) var yaw: Double = 0
    /// See ``yaw``.
    public internal(set) var pitch: Double = 0
    /// See ``yaw``.
    public internal(set) var roll: Double = 0
    /// The mirror parameter of the Mei model; nil for the others.
    public internal(set) var xi: Double?
    /// The focal length along x, in canvas pixels; nil for an equidistant lens.
    public internal(set) var fx: Double?
    /// The focal length along y, in canvas pixels; nil for an equidistant lens.
    public internal(set) var fy: Double?
    /// The first radial term: r² of the Mei model, θ² of the Kannala-Brandt one.
    public internal(set) var k1: Double = 0
    /// The radial term of the fourth power.
    public internal(set) var k2: Double = 0
    /// The radial term of the sixth power.
    public internal(set) var k3: Double = 0
    /// The radial term of the eighth power; 0 when the calibration has none.
    public internal(set) var k4: Double = 0
    /// The radial term of the tenth power; 0 when the calibration has none.
    public internal(set) var k5: Double = 0
    /// The first tangential term of the Mei model.
    public internal(set) var p1: Double = 0
    /// The second tangential term of the Mei model.
    public internal(set) var p2: Double = 0
    /// The distance from the centre, in canvas pixels, at which an equidistant
    /// lens shows a direction 100° off its axis; nil for the other models.
    public internal(set) var radius: Double?
    /// The rotation from the view to the frame of this lens, when the
    /// calibration gives it whole (DJI). It stands for an upright camera; the
    /// pose is not used then. ``SphericalGeometry/viewToInputs`` has the
    /// levelled one.
    public internal(set) var viewToLens: Mat3?

    init(
        cx: Double, cy: Double,
        yaw: Double = 0, pitch: Double = 0, roll: Double = 0,
        xi: Double? = nil, fx: Double? = nil, fy: Double? = nil,
        k1: Double = 0, k2: Double = 0, k3: Double = 0, k4: Double = 0, k5: Double = 0,
        p1: Double = 0, p2: Double = 0,
        radius: Double? = nil,
        viewToLens: Mat3? = nil
    ) {
        self.cx = cx; self.cy = cy
        self.yaw = yaw; self.pitch = pitch; self.roll = roll
        self.xi = xi; self.fx = fx; self.fy = fy
        self.k1 = k1; self.k2 = k2; self.k3 = k3; self.k4 = k4; self.k5 = k5
        self.p1 = p1; self.p2 = p2
        self.radius = radius
        self.viewToLens = viewToLens
    }
}

/// The window of the sensor the frames of a video show (field 27 of an
/// Insta360 trailer), in canvas pixels: a window of `width` × `height` cut
/// from the area of `sourceWidth` × `sourceHeight` each lens owns on the
/// canvas, centred in it and moved by the offsets. "5952 5952 5984 5984" on
/// an X3 photo, "5376 5376 5312 5312" on an X5 video (measured: the seam is
/// sharpest there, not on the whole square).
///
/// ``LensCalibration/frameRect(ofLens:)`` applies it.
public nonisolated struct SensorWindow: Codable, Hashable, Sendable {
    /// The width of the area the window is cut from.
    public internal(set) var sourceWidth: Int
    /// The height of the area the window is cut from.
    public internal(set) var sourceHeight: Int
    /// The width of the window.
    public internal(set) var width: Int
    /// The height of the window.
    public internal(set) var height: Int
    /// How far the window is moved right from the middle of the area.
    public internal(set) var offsetX: Int
    /// How far the window is moved down from the middle of the area.
    public internal(set) var offsetY: Int

    init(sourceWidth: Int, sourceHeight: Int, width: Int, height: Int, offsetX: Int = 0, offsetY: Int = 0) {
        self.sourceWidth = sourceWidth; self.sourceHeight = sourceHeight
        self.width = width; self.height = height
        self.offsetX = offsetX; self.offsetY = offsetY
    }

    /// Whether the window can place a frame: positive sizes.
    var isUsable: Bool { sourceWidth > 0 && sourceHeight > 0 && width > 0 && height > 0 }
}

/// A rectangle of the calibration canvas, in pixels, top-left origin.
public nonisolated struct CanvasRect: Hashable, Sendable {
    /// The left edge.
    public let x: Double
    /// The top edge.
    public let y: Double
    /// The width.
    public let width: Double
    /// The height.
    public let height: Double
}

/// The calibration of a dual fisheye camera.
///
/// Its pixels are those of a calibration canvas, not of the video: the canvas
/// has one area per lens, side by side, and is the same for every frame size
/// the camera records. ``frameRect(ofLens:)`` says which part of it the frame of
/// a lens shows; that rectangle covers the whole picture of the lens. Map a
/// canvas point `p` to the picture with `(p − rect.origin) / rect.size`.
///
/// The encoded form is stable and includes ``serial``.
public nonisolated struct LensCalibration: Codable, Hashable, Sendable {
    /// The projection both lenses follow.
    public internal(set) var model: LensModel
    /// Lens 0 first: the lens on the back of an Insta360 (stream `00`), the
    /// rear lens of an Osmo 360 (stream 0).
    public internal(set) var lenses: [Lens]
    /// The width of the area each lens owns on the canvas: lens i's area starts
    /// at x = i · areaWidth. 5952 on the X3, 8000 on the X4, 5376 on the X5,
    /// 3840 on the Osmo 360.
    public internal(set) var areaWidth: Double
    /// The height of each area: 5952 on the X3, 6000 on the X4, 5376 on the X5,
    /// 3840 on the Osmo 360.
    public internal(set) var areaHeight: Double
    /// The part of each area the video frames show; nil for the whole area.
    public internal(set) var window: SensorWindow?
    /// The direction of gravity, unit length, that levels the picture.
    ///
    /// For an Insta360 it is in the body frame (x right, y down, z along lens
    /// 0), the mean over the start of the recording. For an Osmo 360 it is in
    /// its IMU frame (x forward, y left, z up), at the first frame. It is
    /// measured when ``gravity`` is ``GravitySource/imu``, else a placeholder
    /// for an upright camera. ``SphericalGeometry`` has it applied.
    public internal(set) var downBody: Vec3 = Leveling.uprightDown
    /// The camera's serial number, when the file has one. It identifies one
    /// person's camera: do not log or share it.
    public internal(set) var serial: String?
    /// The camera's name for itself, such as "Insta360 X5"; nil when the file
    /// does not say.
    public internal(set) var cameraModel: String?
    /// Whether these are the camera's own values. A caller who needs a measured
    /// calibration refuses ``CalibrationSource/nominal``.
    public internal(set) var source: CalibrationSource = .file
    /// Largest angle off its axis, in degrees, a lens is read at: 100 on the
    /// Insta360 cameras, 94 on the Osmo 360.
    public internal(set) var maxTheta: Double = LensProjection.insta360MaxTheta
    /// The angle off axis, in degrees, where a lens starts to blend into the
    /// other: 85 on the Insta360 cameras, 87 on the Osmo 360. Up to it the lens
    /// is used alone. A lens weighs `1 − smoothstep(blendStart, blendEnd, θ)`,
    /// and the weights of the two are made to add up to 1.
    public internal(set) var blendStart: Double = LensProjection.insta360BlendStart
    /// The angle off axis, in degrees, from which a lens adds nothing: 95 on the
    /// Insta360 cameras, 93 on the Osmo 360. Where no lens has weight but one
    /// sees the direction, the one closer to its axis is taken alone.
    public internal(set) var blendEnd: Double = LensProjection.insta360BlendEnd
    /// Where ``downBody`` came from.
    public internal(set) var gravity: GravitySource = .none

    init(
        model: LensModel,
        lenses: [Lens],
        areaWidth: Double,
        areaHeight: Double,
        window: SensorWindow? = nil,
        downBody: Vec3 = Leveling.uprightDown,
        serial: String? = nil,
        cameraModel: String? = nil,
        source: CalibrationSource = .file,
        maxTheta: Double = LensProjection.insta360MaxTheta,
        blendStart: Double = LensProjection.insta360BlendStart,
        blendEnd: Double = LensProjection.insta360BlendEnd,
        gravity: GravitySource = .none
    ) {
        self.model = model
        self.lenses = lenses
        self.areaWidth = areaWidth
        self.areaHeight = areaHeight
        self.window = window
        self.downBody = downBody
        self.serial = serial
        self.cameraModel = cameraModel
        self.source = source
        self.maxTheta = maxTheta
        self.blendStart = blendStart
        self.blendEnd = blendEnd
        self.gravity = gravity
    }

    /// A calibration whose areas are squares of `canvasSquare` pixels.
    init(
        model: LensModel,
        lenses: [Lens],
        canvasSquare: Double,
        window: SensorWindow? = nil,
        downBody: Vec3 = Leveling.uprightDown,
        serial: String? = nil,
        cameraModel: String? = nil,
        source: CalibrationSource = .file,
        maxTheta: Double = LensProjection.insta360MaxTheta,
        blendStart: Double = LensProjection.insta360BlendStart,
        blendEnd: Double = LensProjection.insta360BlendEnd,
        gravity: GravitySource = .none
    ) {
        self.init(
            model: model, lenses: lenses, areaWidth: canvasSquare, areaHeight: canvasSquare, window: window,
            downBody: downBody, serial: serial, cameraModel: cameraModel, source: source,
            maxTheta: maxTheta, blendStart: blendStart, blendEnd: blendEnd, gravity: gravity
        )
    }

    /// The side of the square of a lens: its area height (the areas of the
    /// X3, X5 and Osmo 360 are squares; the X4's are wider than high).
    var canvasSquare: Double { areaHeight }

    /// The rectangle of the canvas the picture of lens `index` shows: its area,
    /// or the sensor window centred in the area and moved by the offsets.
    ///
    /// It covers the whole track of the lens, or its half of a side-by-side
    /// frame (``SphericalGeometry/regions``). Nil for a lens the calibration
    /// does not have.
    public func frameRect(ofLens index: Int) -> CanvasRect? {
        lenses.indices.contains(index) ? canvasFrame(ofLens: index) : nil
    }

    /// `frameRect(ofLens:)` for an index already known to be one of `lenses`.
    func canvasFrame(ofLens index: Int) -> CanvasRect {
        let originX = Double(index) * areaWidth
        guard let window, window.isUsable else {
            return CanvasRect(x: originX, y: 0, width: areaWidth, height: areaHeight)
        }
        return CanvasRect(
            x: originX + Double(window.sourceWidth - window.width) / 2 + Double(window.offsetX),
            y: Double(window.sourceHeight - window.height) / 2 + Double(window.offsetY),
            width: Double(window.width),
            height: Double(window.height)
        )
    }

    /// This calibration in the pixels of a frame whose squares have
    /// `frameSquare` pixels a side rather than in canvas pixels: for a renderer
    /// that reads frame pixels straight. Angles and distortion do not change;
    /// the window scales with the canvas.
    func scaled(toFrameSquare frameSquare: Int) -> LensCalibration {
        let scale = Double(frameSquare) / canvasSquare
        var copy = self
        copy.areaWidth = areaWidth * scale
        copy.areaHeight = Double(frameSquare)
        copy.lenses = lenses.map { lens in
            var scaled = lens
            scaled.cx = lens.cx * scale
            scaled.cy = lens.cy * scale
            scaled.fx = lens.fx.map { $0 * scale }
            scaled.fy = lens.fy.map { $0 * scale }
            scaled.radius = lens.radius.map { $0 * scale }
            return scaled
        }
        copy.window = window.map { w in
            SensorWindow(
                sourceWidth: Int((Double(w.sourceWidth) * scale).rounded()),
                sourceHeight: Int((Double(w.sourceHeight) * scale).rounded()),
                width: Int((Double(w.width) * scale).rounded()),
                height: Int((Double(w.height) * scale).rounded()),
                offsetX: Int((Double(w.offsetX) * scale).rounded()),
                offsetY: Int((Double(w.offsetY) * scale).rounded())
            )
        }
        return copy
    }
}
