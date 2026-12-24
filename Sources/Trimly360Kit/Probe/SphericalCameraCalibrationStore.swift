//
//  SphericalCameraCalibrationStore.swift
//  Trimly360Kit
//
//  The one thing a probe can use from outside of the file: what another file of
//  the same camera said about its lenses. Where that is kept is the caller's.
//

/// An Insta360 camera's lens parameters by serial number, kept across files by
/// the caller. Optional: a probe without a store still works.
///
/// ``SphericalProbeRequest/inspect(reading:cameras:)`` calls both methods
/// synchronously, on the thread it runs on, and does not keep the store. The
/// store does its own locking if it is used from several threads.
///
/// A serial number identifies one person's camera. Treat the records as
/// private data.
public nonisolated protocol SphericalCameraCalibrationStore {
    /// Keeps `calibration` for its ``LensCalibration/serial``.
    ///
    /// It comes from a file's own calibration string, has a serial that is not
    /// empty, and holds only what is true of the camera in every recording: no
    /// sensor window, upright, no gravity. Store it as it is.
    func rememberCamera(_ calibration: LensCalibration)

    /// The calibration kept for `serial`, or nil if there is none.
    func camera(serial: String) -> LensCalibration?
}
