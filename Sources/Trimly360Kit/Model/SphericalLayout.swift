//
//  SphericalLayout.swift
//  Trimly360Kit
//
//  How a spherical video holds its picture: two fisheye lenses (one track
//  side by side, or one track per lens) with their calibration, the six EAC
//  faces of a GoPro in two tracks, or a stitched equirectangular picture
//  (whole sphere or cropped). This is a fact of the file, probed once; whatever
//  renders the file reads it. Static only: what changes over the recording —
//  the camera's attitude, a GoPro's gravity — is telemetry, read on demand into
//  `SphericalMotionData` and never part of a layout, so a layout stays small,
//  comparable and cheap to store.
//

@_spi(Trimly360Kit) import TrimlyMediaKit
import CoreMedia
import Foundation

/// Which video tracks of the asset hold the lenses of a fisheye pair.
public nonisolated enum DualFisheyeSource: Codable, Hashable, Sendable {
    /// One track, both lenses side by side: lens 0 in the left half, lens 1
    /// in the right half (Insta360 X3 and older, the proxies).
    case sideBySide(trackID: CMPersistentTrackID)
    /// One track per lens (Insta360 X4 and later, DJI Osmo 360).
    case twoTracks(lens0: CMPersistentTrackID, lens1: CMPersistentTrackID)

    /// The tracks that hold the lenses: one, or lens 0's and then lens 1's.
    /// That can be the reverse of the order of the tracks in the file.
    public var trackIDs: [CMPersistentTrackID] {
        switch self {
        case let .sideBySide(trackID): [trackID]
        case let .twoTracks(lens0, lens1): [lens0, lens1]
        }
    }
}

/// The two video tracks of a GoPro .360 that hold the EAC faces: the first
/// (left, front, right) and the second (bottom, back, top), in moov order.
public nonisolated struct FaceTrackPair: Codable, Hashable, Sendable {
    /// The track of the left, front and right faces.
    public let first: CMPersistentTrackID
    /// The track of the bottom, back and top faces.
    public let second: CMPersistentTrackID
}

/// How a 360° video holds its picture.
///
/// The encoded form is stable, so a layout can be stored and compared with a
/// fresh one. It carries the camera's serial number when the file names one
/// (``LensCalibration/serial``).
public nonisolated enum SphericalLayout: Codable, Hashable, Sendable {
    /// Two fisheye lenses: which tracks they are in, and how they are
    /// calibrated.
    case dualFisheye(DualFisheyeSource, LensCalibration)
    /// The two tracks of equi-angular cube map faces of a GoPro MAX or MAX 2.
    case goProEAC(GoProEACGeometry, faceTracks: FaceTrackPair)
    /// A stitched, mono equirectangular picture in the first video track.
    case equirectangular(EquirectBounds)

    /// The video tracks that hold the lenses or the faces: lens 0, or the first
    /// face track, first. Empty for a stitched file, whose picture is in the
    /// first video track.
    public var lensTrackIDs: [CMPersistentTrackID] {
        switch self {
        case let .dualFisheye(source, _): source.trackIDs
        case let .goProEAC(_, tracks): [tracks.first, tracks.second]
        case .equirectangular: []
        }
    }

    /// Whether the file is the raw recording of a camera, as opposed to a
    /// picture someone already stitched.
    var isRawCameraFile: Bool {
        switch self {
        case .dualFisheye, .goProEAC: true
        case .equirectangular: false
        }
    }

    /// The camera, for display: the model the metadata names, or the one the
    /// size of the faces implies. Nil for a stitched file, and for a fisheye
    /// one whose metadata names no model. Not an identity: see ``CameraBody``.
    public var cameraName: String? {
        switch self {
        case let .dualFisheye(_, calibration): calibration.cameraModel
        case let .goProEAC(geometry, _): geometry.cameraName
        case .equirectangular: nil
        }
    }
}
