//
//  SphericalInputError.swift
//  Trimly360Kit
//
//  Mistakes in what a caller asked, kept apart from what a file holds and from
//  the errors of reading it.
//

/// An input no file could have given. What a file holds is never one of these:
/// that is a ``SphericalProbeOutcome``, or an error of the byte source.
public nonisolated enum SphericalInputError: Error, Equatable, Sendable {
    /// A local file was asked for with a URL that is not a file URL.
    case nonFileURL
    /// Two tracks share an id, an id is not positive, or a size is negative.
    case invalidTracks
}
