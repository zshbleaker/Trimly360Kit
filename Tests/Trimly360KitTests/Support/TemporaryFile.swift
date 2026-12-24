//
//  TemporaryFile.swift
//  Trimly360KitTests
//
//  A made-up file on disk, and how often this process has it open: a source
//  that is released must close its file, and one in use must not.
//

import Darwin
import Foundation

/// A temporary file that is removed with the value.
nonisolated final class TemporaryFile: Sendable {
    let url: URL

    init(_ data: Data, extension pathExtension: String? = nil) throws {
        let name = "trimly360-\(UUID().uuidString)" + (pathExtension.map { "." + $0 } ?? "")
        url = FileManager.default.temporaryDirectory.appendingPathComponent(name)
        try data.write(to: url)
    }

    deinit { try? FileManager.default.removeItem(at: url) }

    /// How many descriptors of this process have the file open.
    func openDescriptors() throws -> Int {
        var file = stat()
        guard stat(url.path, &file) == 0 else { throw POSIXError(.ENOENT) }
        return (0..<getdtablesize()).count { descriptor in
            var open = stat()
            return fstat(descriptor, &open) == 0 && open.st_dev == file.st_dev && open.st_ino == file.st_ino
        }
    }
}
