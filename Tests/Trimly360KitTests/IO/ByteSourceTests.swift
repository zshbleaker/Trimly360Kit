//
//  ByteSourceTests.swift
//  Trimly360KitTests
//
//  The contract of `SphericalByteSource`, on the memory and the file source.
//

import Darwin
import Foundation
import Testing
@testable import Trimly360Kit

private nonisolated let bytes = Data(0..<64)

/// A temporary file that is removed with the value.
private nonisolated final class TemporaryFile {
    let url: URL

    init(_ data: Data) throws {
        url = FileManager.default.temporaryDirectory.appendingPathComponent("trimly360-\(UUID().uuidString)")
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

enum SourceKind: CaseIterable {
    case memory
    case file
}

/// A source of the given kind over `data`. The file of a file source is removed
/// right away; the open descriptor keeps its bytes.
private nonisolated func makeSource(_ kind: SourceKind, of data: Data) throws -> any SphericalByteSource {
    switch kind {
    case .memory:
        return SphericalDataSource(data)
    case .file:
        let file = try TemporaryFile(data)
        return try withExtendedLifetime(file) { try LocalSphericalByteSource(url: file.url) }
    }
}

struct ByteSourceTests {
    @Test(arguments: SourceKind.allCases)
    func readsBoundedRanges(_ kind: SourceKind) throws {
        let source = try makeSource(kind, of: bytes)
        #expect(source.length == 64)
        #expect(try source.read(at: 0, count: 4) == Data([0, 1, 2, 3]))
        #expect(try source.read(at: 10, count: 3) == Data([10, 11, 12]))
    }

    @Test(arguments: SourceKind.allCases)
    func shortReadOnlyAtTheEnd(_ kind: SourceKind) throws {
        let source = try makeSource(kind, of: bytes)
        #expect(try source.read(at: 60, count: 100) == Data([60, 61, 62, 63]))
        #expect(try source.read(at: 0, count: 64).count == 64)
        #expect(try source.read(at: 0, count: 65).count == 64)
    }

    /// The end of such a range is past the largest integer.
    @Test(arguments: SourceKind.allCases)
    func aHugeCountStopsAtTheEnd(_ kind: SourceKind) throws {
        let source = try makeSource(kind, of: bytes)
        #expect(try source.read(at: 0, count: .max).count == 64)
        #expect(try source.read(at: 60, count: .max) == Data([60, 61, 62, 63]))
        #expect(try SphericalDataSource(bytes[16..<32]).read(at: 14, count: .max) == Data([30, 31]))
    }

    @Test(arguments: SourceKind.allCases)
    func nothingOutsideTheFile(_ kind: SourceKind) throws {
        let source = try makeSource(kind, of: bytes)
        #expect(try source.read(at: 64, count: 1).isEmpty)
        #expect(try source.read(at: 1000, count: 1).isEmpty)
        #expect(try source.read(at: -1, count: 4).isEmpty)
        #expect(try source.read(at: 0, count: 0).isEmpty)
        #expect(try source.read(at: 0, count: -1).isEmpty)
    }

    @Test(arguments: SourceKind.allCases)
    func anEmptyFileHasNoBytes(_ kind: SourceKind) throws {
        let source = try makeSource(kind, of: Data())
        #expect(source.length == 0)
        #expect(try source.read(at: 0, count: 4).isEmpty)
    }

    @Test(arguments: SourceKind.allCases)
    func batchKeepsOrderAndDuplicates(_ kind: SourceKind) throws {
        let source = try makeSource(kind, of: bytes)
        let answers = try source.read([8..<10, 0..<2, 8..<10, 62..<70, 64..<66, 5..<5])
        #expect(answers.map { Array($0) } == [[8, 9], [0, 1], [8, 9], [62, 63], [], []])
        #expect(try source.read([]).isEmpty)
    }

    @Test func aSliceIsAContainerOfItsOwn() throws {
        let slice = bytes[16..<32]
        #expect(slice.startIndex == 16)
        let source = SphericalDataSource(slice)
        #expect(source.length == 16)
        #expect(try source.read(at: 0, count: 3) == Data([16, 17, 18]))
        #expect(try source.read(at: 14, count: 8) == Data([30, 31]))
        #expect(try source.read(at: 16, count: 1).isEmpty)
        // What a read returns is a slice too, and need not start at zero.
        let part = try source.read(at: 2, count: 2)
        #expect(part.startIndex == 18)
        #expect(part[part.startIndex] == 18)
    }

    @Test func aMissingFileThrows() {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("trimly360-\(UUID().uuidString)")
        #expect {
            _ = try LocalSphericalByteSource(url: url)
        } throws: { error in
            (error as? POSIXError)?.code == .ENOENT
        }
    }

    /// Its path may name a file here all the same: that is not the file asked for.
    @Test func aURLThatIsNoFileURLThrows() throws {
        let file = try TemporaryFile(bytes)
        let remote = try #require(URL(string: "https://example.com" + file.url.path))
        #expect(remote.path == file.url.path)
        #expect(throws: SphericalInputError.nonFileURL) { _ = try LocalSphericalByteSource(url: remote) }
    }

    @Test func releasingTheSourceClosesTheFile() throws {
        let file = try TemporaryFile(bytes)
        #expect(try file.openDescriptors() == 0)
        var source: LocalSphericalByteSource? = try LocalSphericalByteSource(url: file.url)
        #expect(try file.openDescriptors() == 1)
        #expect(try source?.read(at: 0, count: 1).count == 1)
        source = nil
        #expect(try file.openDescriptors() == 0)
    }
}
