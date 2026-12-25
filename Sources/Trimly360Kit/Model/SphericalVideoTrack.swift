//
//  SphericalVideoTrack.swift
//  Trimly360Kit
//
//  The facts of a video track of a 360° file: what a probe request is made of,
//  and what a sampler places a lens in.
//

import CoreMedia
import Foundation

/// One video track of a file.
public nonisolated struct SphericalVideoTrack: Codable, Hashable, Sendable {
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
