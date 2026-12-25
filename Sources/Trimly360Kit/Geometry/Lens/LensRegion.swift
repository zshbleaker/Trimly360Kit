//
//  LensRegion.swift
//  Trimly360Kit
//
//  The part of a video track that the picture of one lens fills: what the
//  samplers read, and what the geometry of a layout hands a renderer.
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
