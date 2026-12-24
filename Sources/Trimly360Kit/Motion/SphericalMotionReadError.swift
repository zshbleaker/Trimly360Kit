//
//  SphericalMotionReadError.swift
//  Trimly360Kit
//
//  The failures of a telemetry read that are the file's, not the byte source's.
//

import Foundation

/// Why the telemetry of a file could not be read, as opposed to there being
/// none (``SphericalMotionReader/read(_:layout:)`` returns nil then).
public nonisolated enum SphericalMotionReadError: LocalizedError, Equatable {
    /// The tables of the metadata track are larger than the library reads
    /// (32 MiB, about 11 hours at 50 fps); `size` is their length in bytes.
    case sampleTableTooLarge(size: Int64)
    /// The file ends inside its movie box, as an incomplete copy does.
    case truncatedMoov

    /// An English description for logs, without a file name.
    public var errorDescription: String? {
        switch self {
        case let .sampleTableTooLarge(size):
            "Motion metadata track is \(size) bytes, above the \(MP4SampleTable.maxTrackLength)-byte limit."
        case .truncatedMoov:
            "Motion metadata moov ended before its declared size."
        }
    }
}
