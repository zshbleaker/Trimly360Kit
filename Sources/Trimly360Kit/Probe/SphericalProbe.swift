//
//  SphericalProbe.swift
//  Trimly360Kit
//
//  The rules that turn what a container holds into the `SphericalLayout` it is
//  stitched with, as pure functions, and the track facts they are asked with.
//  The reads and their order are `SphericalProbeRequest.inspect`'s.
//
//  Rules, after raw360-formats `raw_360_detection.dart` and its format docs
//  (MIT, see THIRD_PARTY_NOTICES.md):
//  - `.insv`: the trailer tells the calibration (V3 → V6 → V1), the window of
//    field 27, the track order (field 80 / 131) and gravity (record 3). Two
//    square tracks are one lens each; one track of two squares side by side
//    is the X3 layout. Without a trailer the nominal X3 stands in.
//  - `.osv`: the camd box, slots 1 / 2 = streams 0 / 1; else the nominal Osmo 360.
//    The first djmd frame's attitude levels it once (`DJIMotionReader.startDown`).
//  - `.360`: the first two video tracks of equal size that fit the EAC layout.
//  - Anything else: a projection the format description declares (mono only:
//    a frame-packed stereo one is no layout), else the `sv3d` / V1 boxes —
//    equirectangular, mono only.
//
//  Nothing here imports AVFoundation.
//

@_spi(Trimly360Kit) import TrimlyMediaKit
import CoreMedia
import Foundation

/// The facts of a video track a 360° probe is asked with
/// (``SphericalProbe/VideoTrack``).
public nonisolated enum SphericalProbe {
    /// What the declaration of the format description alone says about a
    /// stitched file: nothing (the boxes decide), a layout, or a stereo
    /// picture, which is not unwrapped.
    nonisolated enum DeclaredStitch: Equatable, Sendable {
        case undeclared
        case layout(SphericalLayout)
        case unsupportedStereo
    }

    /// The decision on a declared projection and view packing. A sphere is
    /// declared mono only when no packing is: a frame-packed stereo file
    /// would be unwrapped as one sphere, so it gets no layout, as a stereo
    /// `st3d` gets none from the boxes.
    static func declaredStitch(projection: DeclaredProjection?, viewPacking: DeclaredViewPacking?) -> DeclaredStitch {
        let layout: SphericalLayout
        switch projection {
        case .equirectangular: layout = .equirectangular(.full)
        case .halfEquirectangular: layout = .equirectangular(.frontHalf)
        case .rectilinear, .other, nil: return .undeclared
        }
        return viewPacking == nil ? .layout(layout) : .unsupportedStereo
    }

    /// One video track of a file.
    public nonisolated struct VideoTrack: Codable, Hashable, Sendable {
        /// The track's persistent id in the container (`track_ID`), the same as
        /// `AVAssetTrack.trackID`. It is not an index: a GoPro numbers its two
        /// video tracks 1 and 6.
        public let id: CMPersistentTrackID
        /// The coded width in pixels, before any display rotation. Zero when
        /// it is not known.
        public let width: Int
        /// The coded height in pixels, before any display rotation. Zero when
        /// it is not known.
        public let height: Int

        /// A track as a demuxer reports it.
        ///
        /// - Parameters:
        ///   - id: The track id in the container, positive and unique in the file.
        ///   - width: The coded width in pixels.
        ///   - height: The coded height in pixels.
        public init(id: CMPersistentTrackID, width: Int, height: Int) {
            self.id = id
            self.width = width
            self.height = height
        }

        var isSquare: Bool { width > 0 && width == height }

        /// Two squares side by side, within 1 percent.
        var isSideBySide: Bool {
            width > 0 && height > 0 && abs(Double(width) / Double(height) / 2 - 1) <= 0.01
        }
    }

    // MARK: - Insta360

    /// Two equal square tracks are one lens each, the order by the trailer's
    /// fields 80 / 131; one side-by-side track is the X3 layout. Without a
    /// field that says, two tracks are taken as every X4 and X5 file seen has
    /// them: lens 1 in track 0 (field 80 = 2 has never been seen). Without a calibration string the nominal X3 stands in, marked so.
    static func insta360Layout(trailer: Insta360Trailer?, videoTracks: [VideoTrack]) -> SphericalLayout? {
        let source: DualFisheyeSource
        let lensSide: Int
        if videoTracks.count >= 2, videoTracks[0].isSquare, videoTracks[1].width == videoTracks[0].width, videoTracks[1].height == videoTracks[0].height {
            let order = Insta360TrailerReader.trackOrder(trailer)
            let lensOfTrack0 = order.source == .default ? 1 : order.lensOfTrack0
            source = lensOfTrack0 == 1
                ? .twoTracks(lens0: videoTracks[1].id, lens1: videoTracks[0].id)
                : .twoTracks(lens0: videoTracks[0].id, lens1: videoTracks[1].id)
            lensSide = videoTracks[0].width
        } else if let first = videoTracks.first, first.isSideBySide {
            source = .sideBySide(trackID: first.id)
            lensSide = first.height
        } else {
            return nil
        }
        var calibration = trailer.flatMap { Insta360Calibration.calibration(of: $0) } ?? Insta360Calibration.nominalX3(frameSquare: lensSide)
        if calibration.source == .file, let crop = trailer?.crop, crop.isUsable {
            calibration.window = crop
        }
        return .dualFisheye(source, calibration)
    }

    /// The same, with `cameras` standing in for a calibration string the file
    /// lost (a trailer another tool trimmed): a file with one teaches the store
    /// its camera, a file without one borrows it by serial, with its own window
    /// and gravity — never another recording's.
    static func insta360Layout(
        trailer: Insta360Trailer?, videoTracks: [VideoTrack], cameras: (any SphericalCameraCalibrationStore)?
    ) -> SphericalLayout? {
        let detected = insta360Layout(trailer: trailer, videoTracks: videoTracks)
        guard let cameras, let trailer, let serial = trailer.serial, !serial.isEmpty,
              case .dualFisheye(let lenses, let calibration) = detected else { return detected }
        if calibration.source == .file {
            cameras.rememberCamera(cameraOnly(calibration))
            return detected
        }
        guard let kept = cameras.camera(serial: serial) else { return detected }
        // Cleaned again on the way out: a store may hold older records.
        var borrowed = cameraOnly(kept)
        borrowed.source = .cachedSerial
        borrowed.window = trailer.crop.flatMap { $0.isUsable ? $0 : nil }
        if let acceleration = trailer.meanAccelerometer {
            borrowed.downBody = Leveling.downBodyFromAccelerometer(acceleration)
            borrowed.gravity = .imu
        }
        return .dualFisheye(lenses, borrowed)
    }

    /// `calibration` without what belongs to one recording: the sensor window
    /// and the gravity that levels it.
    private static func cameraOnly(_ calibration: LensCalibration) -> LensCalibration {
        var camera = calibration
        camera.window = nil
        camera.downBody = Leveling.uprightDown
        camera.gravity = .none
        return camera
    }

    // MARK: - DJI

    /// Two equal square tracks: stream 0 is lens 0 (rear), stream 1 lens 1
    /// (front), as the camd slots 1 and 2 are. Without a camd box the nominal
    /// Osmo 360 stands in. `startDown`, gravity in the IMU frame at the start
    /// of the recording (`DJIMotionReader.startDown`), levels the picture once
    /// as an Insta360's mean gravity does; without it the camera is upright.
    static func djiLayout(calibration: DJIOSVCalibration?, videoTracks: [VideoTrack], startDown: Vec3? = nil) -> SphericalLayout? {
        guard videoTracks.count >= 2, videoTracks[0].isSquare,
              videoTracks[1].width == videoTracks[0].width, videoTracks[1].height == videoTracks[0].height else { return nil }
        var lensCalibration = calibration?.calibration ?? DJICamdBox.nominalOsmo360()
        if let startDown {
            lensCalibration.downBody = startDown
            lensCalibration.gravity = .imu
        }
        return .dualFisheye(.twoTracks(lens0: videoTracks[0].id, lens1: videoTracks[1].id), lensCalibration)
    }

    // MARK: - GoPro

    /// The first two video tracks give the EAC geometry; the gravity at the
    /// start of the recording levels its yaw axis (each later frame is
    /// levelled by its own gravity once the telemetry is read).
    static func goProLayout(videoTracks: [VideoTrack], startDown: Vec3? = nil) -> SphericalLayout? {
        guard videoTracks.count >= 2,
              var geometry = GoProEACGeometry.geometry(trackSizes: videoTracks.prefix(2).map { (width: $0.width, height: $0.height) }) else { return nil }
        geometry.startDown = startDown
        return .goProEAC(geometry, faceTracks: FaceTrackPair(first: videoTracks[0].id, second: videoTracks[1].id))
    }

    // MARK: - Stitched

    /// An equirectangular projection the boxes declare, mono (or unsaid)
    /// only. Stereo files, cube maps and meshes are named but not unwrapped;
    /// a stereo mode without a projection is no evidence of a sphere.
    static func stitchedOutcome(metadata: SphericalVideoMetadata?) -> SphericalProbeOutcome {
        guard let metadata, let projection = metadata.projection else { return .noEvidence }
        guard metadata.stereo == nil || metadata.stereo == .mono else { return .unsupported(.stereoPacking) }
        switch projection {
        case .cubemap: return .unsupported(.cubemap)
        case .mesh: return .unsupported(.mesh)
        case let .equirectangular(bounds):
            return bounds.isUsable ? .supported(.equirectangular(bounds)) : .unsupported(.invalidBounds)
        }
    }
}
