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

/// What an equirectangular picture leaves out: the fractions of the full
/// sphere's height and width cropped from its edges (Spherical Video V2
/// `equi`), 0 for the whole sphere.
///
/// The full picture covers longitudes −180° … 180° from left to right and
/// latitudes 90° … −90° from top to bottom.
public nonisolated struct EquirectBounds: Codable, Hashable, Sendable {
    /// The fraction of the height cropped from the top.
    public internal(set) var top: Double = 0
    /// The fraction of the height cropped from the bottom.
    public internal(set) var bottom: Double = 0
    /// The fraction of the width cropped from the left.
    public internal(set) var left: Double = 0
    /// The fraction of the width cropped from the right.
    public internal(set) var right: Double = 0

    /// Bounds as a file declares them, whatever they are: ``isUsable`` says
    /// whether they can be shown.
    init(declaredTop top: Double = 0, bottom: Double = 0, left: Double = 0, right: Double = 0) {
        self.top = top; self.bottom = bottom; self.left = left; self.right = right
    }

    /// Bounds that leave a picture, or nil: every fraction has to be finite and
    /// not negative, and left and right, as well as top and bottom, have to add
    /// up to less than 1.
    public init?(top: Double = 0, bottom: Double = 0, left: Double = 0, right: Double = 0) {
        self.init(declaredTop: top, bottom: bottom, left: left, right: right)
        guard isUsable else { return nil }
    }

    /// The whole sphere.
    public static let full = EquirectBounds(declaredTop: 0)

    /// The front half of the sphere, as VR180 files crop it (0.25 on each side).
    public static let frontHalf = EquirectBounds(declaredTop: 0, bottom: 0, left: 0.25, right: 0.25)

    /// Whether the picture covers about the front half only (VR180): left and
    /// right bounds adding up to 0.4 … 0.6 of the width.
    var isHalfSphere: Bool {
        let cropped = left + right
        return cropped >= 0.4 && cropped <= 0.6
    }

    /// Whether the bounds leave a picture at all. A layout only ever has usable
    /// ones; the metadata of a file and a decoded value may not.
    public var isUsable: Bool {
        [top, bottom, left, right].allSatisfy { $0.isFinite && $0 >= 0 } && left + right < 1 && top + bottom < 1
    }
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
