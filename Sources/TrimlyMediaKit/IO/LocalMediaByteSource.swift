//
//  LocalMediaByteSource.swift
//  TrimlyMediaKit
//
//  A file on a volume, read with `pread`: no shared seek position, so reads
//  from several threads do not disturb each other.
//

import Darwin
import Foundation

/// A ``MediaByteSource`` over a local file.
///
/// The file is opened when the source is made and closed when the source is
/// released. ``length`` is taken once, when the file is opened, so the file
/// should not be written to while the source is in use.
///
/// The source does not start or stop security-scoped access. A caller who
/// needs it holds it from before the initialiser until after the last read.
public nonisolated final class LocalMediaByteSource: MediaByteSource {
    private let descriptor: Int32
    public let length: Int64

    /// Opens the file at a file URL for reading.
    ///
    /// - Throws: ``MediaInputError/nonFileURL`` for any other URL, and
    ///   `POSIXError` if the file cannot be opened or its size cannot be read.
    public init(url: URL) throws {
        guard url.isFileURL else { throw MediaInputError.nonFileURL }
        let fd = url.withUnsafeFileSystemRepresentation { path in path.map { Darwin.open($0, O_RDONLY) } ?? -1 }
        guard fd >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        // Reads use pread, so the descriptor position is free for the size query.
        let end = lseek(fd, 0, SEEK_END)
        guard end >= 0 else {
            let code = errno
            Darwin.close(fd)
            throw POSIXError(POSIXErrorCode(rawValue: code) ?? .EIO)
        }
        descriptor = fd
        length = end
    }

    deinit { Darwin.close(descriptor) }

    /// - Throws: `POSIXError` if the system cannot read the file.
    public func read(at offset: Int64, count: Int) throws -> Data {
        guard offset >= 0, offset < length, count > 0 else { return Data() }
        var data = Data(count: Int(min(Int64(count), length - offset)))
        let filled = try data.withUnsafeMutableBytes { buffer in
            var total = 0
            while total < buffer.count {
                let result = pread(descriptor, buffer.baseAddress!.advanced(by: total), buffer.count - total, offset + Int64(total))
                if result < 0 {
                    if errno == EINTR { continue }
                    throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
                }
                if result == 0 { break }
                total += result
            }
            return total
        }
        data.count = filled
        return data
    }
}
