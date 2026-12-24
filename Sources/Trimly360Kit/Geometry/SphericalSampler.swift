//
//  SphericalSampler.swift
//  Trimly360Kit
//
//  From a direction of the sphere to the pixels of the source that show it,
//  by video track: the answer to "where is this in the file" for every
//  layout, lens models, face table, overlaps and blending included. For
//  checking a renderer or reading a few points, not for drawing frames: it
//  works out one direction at a time (`RawSamplers.swift`).
//

import CoreMedia
import Foundation

/// Where a direction of the sphere is found in the video: the reference answer
/// to check a renderer against, or a way to read a few points.
///
/// It has the lens models, the face table, the overlaps and the blending of the
/// layout in it, levelled by the layout's own gravity. It works out one
/// direction at a time and is far too slow to draw frames with.
public nonisolated struct SphericalSampler: Sendable {
    /// One read of the source.
    ///
    /// The place is in continuous pixels of the size the track was given with,
    /// from the top-left corner; the centre of the first pixel is (0.5, 0.5).
    /// Read it bilinearly.
    public nonisolated struct Sample: Hashable, Sendable {
        /// The video track to read.
        public let trackID: CMPersistentTrackID
        /// Pixels from the left edge of the track's picture.
        public let x: Double
        /// Pixels from the top edge of the track's picture.
        public let y: Double
        /// The share of the direction's colour this read gives, above 0 and at
        /// most 1.
        public let weight: Double
    }

    private let sampler: any RawSampler
    /// The track of each texture `sampler` numbers.
    private let trackIDs: [CMPersistentTrackID]

    /// The sampler of `layout` over `tracks`, the video tracks of the file in
    /// their order (a stitched picture is in the first): the ones of
    /// ``SphericalInspection/request``.
    ///
    /// Nil when a track the
    /// layout names is not among them, or has a size the layout cannot have:
    /// a pair of lenses in two tracks is two equal squares, side by side in
    /// one it is twice as wide as high, and the faces of a GoPro have the size
    /// their geometry was made from.
    public init?(layout: SphericalLayout, tracks: [SphericalProbe.VideoTrack]) {
        func track(_ id: CMPersistentTrackID) -> SphericalProbe.VideoTrack? {
            tracks.first { $0.id == id }
        }
        switch layout {
        case let .dualFisheye(source, calibration):
            let used: [SphericalProbe.VideoTrack]
            switch source {
            case let .sideBySide(id):
                guard let frame = track(id), frame.isSideBySide else { return nil }
                used = [frame]
            case let .twoTracks(id0, id1):
                guard let lens0 = track(id0), let lens1 = track(id1), lens0.isSquare,
                      lens1.width == lens0.width, lens1.height == lens0.height else { return nil }
                used = [lens0, lens1]
            }
            sampler = FisheyePairSampler(
                calibration: calibration, regions: layout.geometry.regions,
                textureSizes: used.map { TextureSize(width: $0.width, height: $0.height) }
            )
            trackIDs = used.map(\.id)
        case let .goProEAC(geometry, faceTracks):
            let used = [track(faceTracks.first), track(faceTracks.second)].compactMap { $0 }
            guard used.count == 2, used.allSatisfy({
                $0.width == geometry.trackWidth && $0.height == geometry.trackHeight
            }) else { return nil }
            sampler = GoProEACSampler(geometry: geometry)
            trackIDs = used.map(\.id)
        case let .equirectangular(bounds):
            guard let picture = tracks.first, picture.width > 0, picture.height > 0 else { return nil }
            sampler = EquirectangularSampler(
                bounds: bounds, textureSize: TextureSize(width: picture.width, height: picture.height)
            )
            trackIDs = [picture.id]
        }
    }

    /// What the source gives to `direction`, a unit vector of the view frame
    /// (x right, y down, z forward).
    ///
    /// Empty where nothing sees it, else shares
    /// that add up to 1. Two of them may read the same track at different
    /// places — the two lenses of a side-by-side frame, the two halves of a
    /// split GoPro face, the two ends of a full circle.
    public func samples(for direction: Vec3) -> [Sample] {
        sampler.samples(for: direction).map {
            Sample(trackID: trackIDs[$0.texture], x: $0.x, y: $0.y, weight: $0.weight)
        }
    }
}
