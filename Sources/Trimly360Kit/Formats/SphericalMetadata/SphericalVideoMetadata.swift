//
//  SphericalVideoMetadata.swift
//  Trimly360Kit
//
//  What Spherical Video V1 and V2 say about a video (google/spatial-media): as
//  values, and as the boxes themselves. The reader and the writer are beside
//  this file.
//

import Foundation

/// How a frame holds its eyes. The raw values are those of the `st3d` box.
public nonisolated enum StereoMode: Int, Codable, Hashable, Sendable {
    /// One picture.
    case mono = 0
    /// The left eye above the right one.
    case topBottom = 1
    /// The left eye to the left of the right one.
    case leftRight = 2
}

/// What the Spherical Video boxes of a file declare. V2 (`st3d`, `sv3d`) comes
/// first, field by field; V1 fills what V2 leaves open.
public nonisolated struct SphericalVideoMetadata: Hashable, Sendable {
    /// The projection of the picture.
    public nonisolated enum Projection: Hashable, Sendable {
        /// Equirectangular, cropped by the bounds. They are the file's own words:
        /// ``EquirectBounds/isUsable`` says whether they leave a picture.
        case equirectangular(EquirectBounds)
        /// A cube map (`cbmp`).
        case cubemap
        /// A mesh (`mshp`), which VR180 cameras write.
        case mesh
    }

    /// The layout of the eyes the file declares; nil when it does not say.
    public internal(set) var stereo: StereoMode?
    /// The projection the file declares; nil without one.
    public internal(set) var projection: Projection?
    /// Whether the file has a V1 box that says it is spherical. It does not say
    /// that the other fields come from it.
    public internal(set) var isSphericalV1 = false

    /// The bounds of an equirectangular ``projection``, usable or not; nil for
    /// another one.
    public var equirectangularBounds: EquirectBounds? {
        if case let .equirectangular(bounds) = projection { return bounds }
        return nil
    }

    var isEmpty: Bool { stereo == nil && projection == nil && !isSphericalV1 }
}

/// The Spherical Video boxes of a file, whole, headers included, so that a copy
/// of the video can keep what ``SphericalVideoMetadata`` has no field for, such as
/// the pose of the projection and the V1 XML.
///
/// They are copied from the file as they are and can hold private fields of the
/// software that wrote them.
public nonisolated struct SphericalVideoTags: Sendable {
    /// The `st3d` box.
    public let stereo: Data?
    /// The `sv3d` box.
    public let projection: Data?
    /// The `uuid` box of Spherical Video V1.
    public let legacy: Data?

    /// Tags from whole boxes, headers included; nil leaves one out.
    public init(stereo: Data? = nil, projection: Data? = nil, legacy: Data? = nil) {
        self.stereo = stereo
        self.projection = projection
        self.legacy = legacy
    }
}
