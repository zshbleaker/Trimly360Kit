//
//  MP4ReadError.swift
//  TrimlyMediaKit
//
//  Failures while reading the file's metadata sample tables.
//

/// A corrupt or oversized sample table. A missing track is a normal result.
///
/// `description` is plain English for logs. It is no `LocalizedError`: a caller that
/// shows it writes its own sentence.
public nonisolated enum MP4ReadError: Error, CustomStringConvertible, Equatable {
    /// The tables of the metadata track are larger than the library reads
    /// (32 MiB, about 11 hours at 50 fps); `size` is their length in bytes.
    case sampleTableTooLarge(size: Int64)
    /// The file ends inside its movie box, as an incomplete copy does.
    case truncatedMoov

    public var description: String {
        switch self {
        case let .sampleTableTooLarge(size):
            "Metadata track is \(size) bytes, above the \(MP4SampleTable.maxTrackLength)-byte limit."
        case .truncatedMoov:
            "Movie box (moov) ended before its declared size."
        }
    }
}
