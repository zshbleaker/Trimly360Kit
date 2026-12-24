//
//  SphericalGeometry.swift
//  Trimly360Kit
//
//  The rotations and texture regions of a layout, in one place: what a
//  renderer needs beside the lens intrinsics, without working out the frames
//  of each camera again. Computed from the layout, never stored with it.
//
//  The matrices are row-major and take column vectors. The view frame has x
//  right, y down and z forward; a GoPro's EAC face table has y up, so its
//  `viewToInputs` is a reflection as well as a rotation (determinant −1) and
//  has no quaternion.
//

import Foundation

/// Where the picture of a lens lies in its video track, in fractions of the
/// track's picture, from the top-left corner.
public nonisolated struct LensRegion: Hashable, Sendable {
    /// Which texture of a sampler holds the lens.
    let texture: Int
    /// The left edge.
    public let x: Double
    /// The top edge.
    public let y: Double
    /// The width.
    public let width: Double
    /// The height.
    public let height: Double
}

/// The fixed rotations and the lens regions of a layout: what a renderer needs
/// beside the lens intrinsics or the face sizes.
///
/// All matrices take a direction of the view frame (x right, y down, z forward)
/// as a column vector. To look elsewhere, multiply a rotation of the view on the
/// right: `viewToInputs[i] * look`.
///
/// To follow the camera's attitude instead of the fixed levelling, replace the
/// mount: with `m` from
/// ``SphericalMotionData/cameraFromView(at:geometry:stabilized:horizonLocked:)``,
/// input i is turned by `viewToInputs[i] * motionMount.transposed * m`.
public nonisolated struct SphericalGeometry: Hashable, Sendable {
    /// The rotation from the view to each input's own frame, levelled by the
    /// gravity in the layout: two for a fisheye pair, lens 0 first (x along the
    /// columns of the lens picture, y along its rows, z the optical axis); one
    /// for a GoPro, into the face-table frame (x right, y up, z forward, so its
    /// determinant is −1); the identity for a stitched picture.
    public let viewToInputs: [Mat3]
    /// The fixed rotation from the view into the frame the camera's attitude is
    /// recorded in (``SphericalMotionTrack``): an Insta360's body frame levelled
    /// by its mean gravity, an Osmo 360's IMU frame levelled by its first
    /// frame's gravity, a GoPro's image frame (its face-table frame with y
    /// turned down again, so a proper rotation), the identity for a stitched
    /// picture.
    public let motionMount: Mat3
    /// Where each lens of a fisheye pair lies in its track, lens 0 first: the
    /// left and the right half of one track, or two whole tracks
    /// (``DualFisheyeSource/trackIDs``). Empty for the other layouts, whose
    /// pictures fill their tracks.
    public let regions: [LensRegion]

    /// EAC's frame has y up; the camera's image frame has it down.
    static let eacFlip = Mat3([1, 0, 0, 0, -1, 0, 0, 0, 1])
}

nonisolated extension SphericalLayout {
    /// The layout's fixed geometry. Computed at every call: read it once and
    /// keep it.
    public var geometry: SphericalGeometry {
        switch self {
        case let .dualFisheye(source, calibration):
            let regions = switch source {
            case .sideBySide: FisheyePairSampler.sideBySideRegions()
            case .twoTracks: FisheyePairSampler.wholeTextureRegions([0, 1])
            }
            return SphericalGeometry(
                viewToInputs: Array(LensProjection.viewToLens(calibration).prefix(2)),
                motionMount: calibration.model == .kannalaBrandt
                    ? LensProjection.djiMount(calibration)
                    : Leveling.bodyFrame(down: calibration.downBody),
                regions: regions
            )
        case let .goProEAC(geometry, _):
            return SphericalGeometry(
                viewToInputs: [geometry.viewToCamera],
                motionMount: SphericalGeometry.eacFlip * geometry.viewToCamera,
                regions: []
            )
        case .equirectangular:
            return SphericalGeometry(viewToInputs: [.identity], motionMount: .identity, regions: [])
        }
    }
}
