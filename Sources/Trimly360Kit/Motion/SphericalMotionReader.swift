//
//  SphericalMotionReader.swift
//  Trimly360Kit
//
//  Which reader a layout's attitude comes from, and whether the layout can have
//  one at all — a stitched picture has no camera left in it, and the vendor
//  that stitched it usually stabilized it too.
//

@_spi(Trimly360Kit) import TrimlyMediaKit
import Foundation

/// Reads the telemetry of a raw recording: how the camera turned while it
/// recorded, and where gravity was.
public nonisolated enum SphericalMotionReader {
    /// Whether it is worth reading a file of `layout` for telemetry. Reads
    /// nothing.
    ///
    /// True for the raw recordings of the three cameras, except an Insta360 file
    /// whose layout found no accelerometer. True does not promise that there is
    /// telemetry: only ``read(_:layout:)`` can tell.
    public static func mayHaveMotion(_ layout: SphericalLayout) -> Bool {
        switch layout {
        case let .dualFisheye(_, calibration):
            // Insta360 levels from its IMU record; an Osmo 360 is Kannala-Brandt.
            calibration.gravity == .imu || calibration.model == .kannalaBrandt
        case .goProEAC:
            true
        case .equirectangular:
            false
        }
    }

    /// The telemetry of a recording: its attitude, in the frame of the layout's
    /// ``SphericalGeometry/motionMount``, and a GoPro's gravity from the same
    /// pass over its packets.
    ///
    /// Reads synchronously on the calling thread, tens of megabytes of a long
    /// recording, and then filters what it read: call it where blocking is
    /// allowed, once per file, and keep the result. How much is read is bounded;
    /// a recording beyond the bound gives data that says it ends early
    /// (``SphericalMotionTrack/isTruncated``).
    ///
    /// - Parameters:
    ///   - source: The whole container of the same file `layout` was found in.
    ///   - layout: That file's layout.
    /// - Returns: The telemetry, or nil when the file has none that is usable
    ///   and for a stitched layout.
    /// - Throws: ``MP4ReadError`` when the telemetry is there but
    ///   cannot be read, and the errors of `source` as they are.
    public static func read(_ source: any MediaByteSource, layout: SphericalLayout) throws -> SphericalMotionData? {
        guard mayHaveMotion(layout) else { return nil }
        switch layout {
        case let .dualFisheye(_, calibration):
            let track = calibration.model == .kannalaBrandt
                ? try DJIMotionReader.read(source)
                : try Insta360MotionReader.read(source)
            return track.map { SphericalMotionData(track: $0) }
        case .goProEAC:
            return try GoProMotionReader.read(source).map { SphericalMotionData(track: $0.attitude, gravity: $0.gravity) }
        case .equirectangular:
            return nil
        }
    }
}
