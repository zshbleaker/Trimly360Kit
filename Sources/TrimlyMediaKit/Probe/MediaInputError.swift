//
//  MediaInputError.swift
//  TrimlyMediaKit
//
//  Mistakes in what a caller asked, kept apart from what a file holds and from
//  the errors of reading it.
//

/// Invalid arguments supplied by the caller.
public nonisolated enum MediaInputError: Error, Equatable, Sendable {
    /// A local file was asked for with a URL that is not a file URL.
    case nonFileURL
    /// Two tracks share an id, an id is not positive, or a size is negative.
    case invalidTracks
}
