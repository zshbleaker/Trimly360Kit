//
//  DeclaredProjection.swift
//  Trimly360Kit
//
//  What the format description of a video track says about its picture: values
//  of the library's own, so that a request can be made without CoreMedia
//  constants and stored.
//

/// The projection the format description of a video track declares
/// (`kCMFormatDescriptionExtension_ProjectionKind`).
public nonisolated enum DeclaredProjection: String, Codable, Hashable, Sendable {
    /// A flat picture.
    case rectilinear
    /// The whole sphere.
    case equirectangular
    /// The front half of the sphere.
    case halfEquirectangular
    /// A projection the library does not know.
    case other
}

/// How the two eyes of a stereo picture share the frame, as the format
/// description declares it (`kCMFormatDescriptionExtension_ViewPackingKind`).
/// Absent for a mono picture. MV-HEVC stereo keeps its eyes in separate layers
/// and declares none either.
public nonisolated enum DeclaredViewPacking: String, Codable, Hashable, Sendable {
    /// The eyes beside each other.
    case sideBySide
    /// The eyes above each other.
    case overUnder
    /// A packing the library does not know.
    case other
}
