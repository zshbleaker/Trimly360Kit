//
//  EquirectBounds.swift
//  Trimly360Kit
//
//  How much of the sphere a stitched equirectangular picture holds: the crop a
//  file declares. A plain value: the samplers, the kernel's arguments and the
//  layout of a file all read it.
//

import Foundation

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
