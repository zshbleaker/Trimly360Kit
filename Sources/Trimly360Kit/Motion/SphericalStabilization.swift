//
//  SphericalStabilization.swift
//  Trimly360Kit
//
//  Gyro stabilization and horizon lock of a 360° file. A 360° picture is
//  stabilized by rotation alone — nothing is cropped — so both are a rotation
//  the stitch multiplies in before the user's view, taken from the attitude the
//  camera recorded (`SphericalMotionTrack`):
//
//  - **Stabilize**: the picture follows a smoothed copy of the camera's
//    attitude instead of the camera itself. Shake goes; a deliberate turn,
//    which the smoothing follows, stays.
//  - **Horizon lock**: the picture's horizon is levelled against gravity at
//    every frame; it keeps facing where the camera (or, with stabilize, its
//    smoothed copy) faces.
//
//  The settings are the user's choice; the attitude is a fact read on demand
//  (`SphericalMotionData`); `SphericalMotionCorrection` joins the two for a
//  renderer. `nil` there means the layout's own fixed levelling; a GoPro's
//  default — its gravity levelling of every frame — is the `.gravity` correction
//  once its telemetry is read.
//
//  Pure logic: Foundation only.
//

import Foundation

/// How a 360° picture should be held steady. Views are unaffected: they look from
/// the steadied picture.
///
/// The encoded form is stable. It has only the fields that differ from
/// ``default``.
public nonisolated struct SphericalStabilization: Codable, Hashable, Sendable {
    /// Whether the picture follows the camera's smoothed attitude, without the
    /// shake, instead of the camera itself.
    public var stabilize: Bool
    /// Whether the horizon is kept level at every frame. Nil leaves it to the
    /// layout (``levelsByDefault(_:)``).
    public var horizonLock: Bool?

    /// Settings; without arguments, ``default``.
    public init(stabilize: Bool = false, horizonLock: Bool? = nil) {
        self.stabilize = stabilize
        self.horizonLock = horizonLock
    }

    /// No stabilization, and the layout's own levelling.
    public static let `default` = SphericalStabilization()

    /// Whether a file of `layout` is kept level at every frame when nothing is
    /// asked for: a GoPro that records gravity
    /// (``GoProEACGeometry/startDown``). Every other layout is levelled once, by
    /// the gravity at its start.
    public static func levelsByDefault(_ layout: SphericalLayout) -> Bool {
        if case let .goProEAC(geometry, _) = layout { return geometry.startDown != nil }
        return false
    }

    /// Whether the horizon is locked, the layout's default filled in.
    public func resolvedHorizonLock(for layout: SphericalLayout) -> Bool {
        horizonLock ?? Self.levelsByDefault(layout)
    }

    /// Whether these settings come to the layout's own levelling and no
    /// stabilization, spelt out or not.
    public func isLayoutDefault(for layout: SphericalLayout) -> Bool {
        !stabilize && resolvedHorizonLock(for: layout) == Self.levelsByDefault(layout)
    }

    /// Whether rendering these settings needs the file's telemetry
    /// (``SphericalMotionReader/read(_:layout:)``): anything but the layout's own
    /// default, and a GoPro's default as well, whose gravity at each frame is
    /// telemetry. Until it is read such a GoPro is levelled by the gravity at its
    /// start.
    public func needsMotionData(for layout: SphericalLayout) -> Bool {
        !isLayoutDefault(for: layout) || Self.levelsByDefault(layout)
    }

    private enum CodingKeys: String, CodingKey { case stabilize, horizonLock }

    public init(from decoder: any Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        stabilize = try values.decodeIfPresent(Bool.self, forKey: .stabilize) ?? false
        horizonLock = try values.decodeIfPresent(Bool.self, forKey: .horizonLock)
    }

    public func encode(to encoder: any Encoder) throws {
        var values = encoder.container(keyedBy: CodingKeys.self)
        if stabilize { try values.encode(stabilize, forKey: .stabilize) }
        try values.encodeIfPresent(horizonLock, forKey: .horizonLock)
    }
}

/// What a renderer turns each frame by, in place of the layout's fixed levelling:
/// ``SphericalStabilization`` joined with the telemetry of a file.
///
/// Comparing two is cheap, however long the recording.
public nonisolated struct SphericalMotionCorrection: Hashable, Sendable {
    nonisolated enum Mode: Hashable, Sendable {
        /// The layout's fixed mount at every frame: a GoPro whose horizon
        /// lock was turned off.
        case fixed
        /// A GoPro's own default: each frame levelled by the gravity it
        /// recorded at that time (`SphericalMotionData.gravity`).
        case gravity
        /// Driven by the recorded attitude.
        case tracked(stabilize: Bool, horizonLock: Bool)
    }

    let mode: Mode
    let data: SphericalMotionData?

    init(mode: Mode, data: SphericalMotionData? = nil) {
        self.mode = mode
        self.data = data
    }

    /// The correction `settings` ask for.
    ///
    /// - Parameters:
    ///   - settings: What the user chose.
    ///   - layout: The layout of the file.
    ///   - data: The telemetry of the same file; nil when it has not been read or
    ///     the file has none.
    /// - Returns: Nil for the layout's own fixed levelling. That is also the
    ///   answer when the settings need an attitude and there is none: the picture
    ///   is then what it is by default, rather than one that half obeys.
    public static func resolve(
        _ settings: SphericalStabilization, layout: SphericalLayout, data: SphericalMotionData?
    ) -> SphericalMotionCorrection? {
        guard !settings.isLayoutDefault(for: layout) else { return layoutDefault(layout, data: data) }
        let lock = settings.resolvedHorizonLock(for: layout)
        guard let data, data.hasAttitude else {
            // A GoPro levels from its gravity alone; switching that off needs no attitude.
            return SphericalStabilization.levelsByDefault(layout) && !lock
                ? SphericalMotionCorrection(mode: .fixed)
                : layoutDefault(layout, data: data)
        }
        guard settings.stabilize || lock else { return SphericalMotionCorrection(mode: .fixed) }
        return SphericalMotionCorrection(mode: .tracked(stabilize: settings.stabilize, horizonLock: lock), data: data)
    }

    /// The layout's own levelling: per frame from a GoPro's read gravity,
    /// otherwise the layout's fixed one (nil).
    private static func layoutDefault(_ layout: SphericalLayout, data: SphericalMotionData?) -> SphericalMotionCorrection? {
        guard SphericalStabilization.levelsByDefault(layout), let data, data.gravity != nil else { return nil }
        return SphericalMotionCorrection(mode: .gravity, data: data)
    }

    /// In `.gravity` mode, the view frame levelled by the gravity at source
    /// time `seconds`, in the face table's frame: what a GoPro's EAC rotation
    /// is at that frame (`SphericalKernelParameters.rotations`). Nil in every
    /// other mode.
    func gravityViewToCamera(at seconds: Double) -> Mat3? {
        guard mode == .gravity else { return nil }
        return data?.gravity?.viewToCamera(at: seconds)
    }

    /// The rotation from the view to the camera's frame at source time
    /// `seconds`, for the layout `geometry` is of: the recorded attitude's
    /// (`SphericalMotionData.cameraFromView`) in `.tracked` mode, the layout's
    /// fixed mount in every other, and where the attitude is not known (none
    /// read, or past the end of a track cut short).
    /// `.gravity` is not a mount: `gravityViewToCamera(at:)` gives its rotation.
    func cameraFromView(at seconds: Double, geometry: SphericalGeometry) -> Mat3 {
        guard case let .tracked(stabilize, horizonLock) = mode else { return geometry.motionMount }
        return data?.cameraFromView(at: seconds, geometry: geometry, stabilized: stabilize, horizonLocked: horizonLock)
            ?? geometry.motionMount
    }
}
