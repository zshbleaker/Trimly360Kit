//
//  SphericalStillContext.swift
//  Trimly360Kit
//
//  What a one-shot still is rendered through besides its `SphericalFrameSpec` — a
//  render input, deliberately not part of any identity, so it is passed next to
//  the spec instead of inside it.
//

/// How a still is levelled.
///
/// It is not part of ``SphericalFrameSpec``: two stills of one frame are the same
/// still, whatever way the telemetry was read.
public nonisolated enum SphericalStillContext: Sendable {
    /// The layout's own levelling: a GoPro's by the gravity at each frame's
    /// time, read through the file's telemetry source; every other layout needs
    /// nothing read. ``SphericalTelemetrySource/none``, or a read that finds
    /// nothing, levels by the layout's start gravity.
    case levelled(SphericalTelemetrySource)
    /// The correction a player shows — nil for the layout's own levelling,
    /// which is not the same as `levelled`: nothing is read for it. For a
    /// still of what is on screen now.
    case showing(SphericalMotionCorrection?)

    /// The layout's own levelling, with nothing read.
    public static let none = SphericalStillContext.levelled(.none)

    /// The correction a still of `layout` renders through: the layout's own
    /// levelling, never the file's stabilization (stills are view- and
    /// setting-free), unless the context shows one. Nothing is read for a
    /// layout whose default needs no telemetry.
    func motion(for layout: SphericalLayout) async -> SphericalMotionCorrection? {
        switch self {
        case .showing(let correction):
            return correction
        case .levelled(let telemetry):
            guard telemetry.isAvailable, SphericalStabilization.default.needsMotionData(for: layout) else { return nil }
            return SphericalMotionCorrection.resolve(.default, layout: layout, data: await telemetry.read())
        }
    }
}
