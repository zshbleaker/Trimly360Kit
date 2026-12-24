//
//  SphericalDataSource.swift
//  Trimly360Kit
//
//  A container that is already in memory: for a small file a caller has
//  loaded, and for tests.
//

import Foundation

/// A ``SphericalByteSource`` over a whole container held in memory.
///
/// The data has to be the container itself, addressable by its offsets. A
/// single box cut out of a file, or the end of a file without what comes
/// before it, is not a container.
public nonisolated struct SphericalDataSource: SphericalByteSource {
    let data: Data

    /// Offset zero is `data.startIndex`, so a slice works as well as a whole
    /// `Data`.
    public init(_ data: Data) { self.data = data }

    public var length: Int64 { Int64(data.count) }

    /// The bytes are a slice of the data given to the initialiser, without a
    /// copy, so their `startIndex` is usually not zero.
    public func read(at offset: Int64, count: Int) throws -> Data {
        guard offset >= 0, offset < Int64(data.count), count > 0 else { return Data() }
        let start = data.startIndex + Int(offset)
        return data[start..<(start + min(count, data.endIndex - start))]
    }
}
