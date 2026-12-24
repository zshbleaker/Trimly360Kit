//
//  SphericalByteSource.swift
//  Trimly360Kit
//
//  What the library reads a video file through. It asks for bounded ranges of
//  the container instead of a URL, so that a file may be local, in memory or
//  behind a network client of the caller's.
//

import Foundation

/// Random access to the bytes of one video container, from its first byte to
/// its last.
///
/// ## Offsets and lengths
///
/// Offsets count bytes from the start of the container, from zero.
/// ``length`` and the content must not change while an operation reads the
/// source.
///
/// ## Short reads
///
/// A read returns fewer bytes than asked for only when it reaches the end of
/// the container, and no bytes at or past the end. The library's own sources
/// also return no bytes for a negative offset or a count of zero or less.
///
/// A short or empty result therefore always means "the file ends here". A
/// source whose transfer fails, times out or is cancelled must throw instead:
/// a truncated result would be taken as a truncated file.
///
/// ## Returned data
///
/// A returned `Data` may be a slice whose `startIndex` is not zero. Index it
/// relative to `startIndex`, or copy it.
///
/// ## Blocking
///
/// Reads are synchronous. The source decides how to satisfy them, and the
/// caller of the library decides where the work runs. A read that may wait,
/// above all on a network, must not run on the main thread or on a thread of
/// Swift's cooperative pool: put the whole operation that uses the source on a
/// queue made for blocking work.
public nonisolated protocol SphericalByteSource: Sendable {
    /// The total length of the container in bytes.
    var length: Int64 { get }

    /// Up to `count` bytes starting at `offset`.
    ///
    /// - Returns: `count` bytes, or fewer if the container ends first; empty
    ///   if `offset` is at or past the end.
    /// - Throws: whatever keeps the source from delivering bytes that exist.
    func read(at offset: Int64, count: Int) throws -> Data

    /// The bytes of several ranges at once.
    ///
    /// The result has one element for each range, in the order the ranges were
    /// given; a range that is given twice is answered twice. Each element is
    /// what ``read(at:count:)`` returns for `lowerBound` and the length of the
    /// range, with the same rules for the end of the container.
    ///
    /// Telemetry is spread through a file in many small pieces, so a source
    /// with a high latency should implement this: how many requests are in
    /// flight, how ranges are combined or cached and how they are retried or
    /// cancelled is up to the source. The default reads one range after the
    /// other.
    func read(_ ranges: [Range<Int64>]) throws -> [Data]
}

nonisolated extension SphericalByteSource {
    /// Reads one range after the other with ``read(at:count:)``, and stops at
    /// the first error.
    public func read(_ ranges: [Range<Int64>]) throws -> [Data] {
        try ranges.map { try read(at: $0.lowerBound, count: Int($0.upperBound - $0.lowerBound)) }
    }
}
