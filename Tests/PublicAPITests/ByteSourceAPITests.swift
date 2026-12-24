//
//  ByteSourceAPITests.swift
//  PublicAPITests
//
//  The byte sources as a caller outside of the package sees them: a plain
//  `import`, and a source of its own.
//

import Foundation
import Synchronization
import Testing
import Trimly360Kit

/// A caller's source that leaves the batch read to the library's default and
/// records what the default asks for.
private nonisolated final class RecordingSource: SphericalByteSource {
    struct Failure: Error {}

    let data: Data
    let failingOffset: Int64?
    private let requests = Mutex<[Range<Int64>]>([])

    init(_ data: Data, failingAt failingOffset: Int64? = nil) {
        self.data = data
        self.failingOffset = failingOffset
    }

    var length: Int64 { Int64(data.count) }
    var recorded: [Range<Int64>] { requests.withLock { $0 } }

    func read(at offset: Int64, count: Int) throws -> Data {
        requests.withLock { $0.append(offset..<offset + Int64(count)) }
        if offset == failingOffset { throw Failure() }
        return try SphericalDataSource(data).read(at: offset, count: count)
    }
}

struct ByteSourceAPITests {
    @Test func theDefaultBatchReadAsksOncePerRange() throws {
        let source = RecordingSource(Data(0..<32))
        let answers = try source.read([4..<8, 0..<1, 4..<8])
        #expect(source.recorded == [4..<8, 0..<1, 4..<8])
        #expect(answers.map { Array($0) } == [[4, 5, 6, 7], [0], [4, 5, 6, 7]])
    }

    @Test func theDefaultBatchReadStopsAtTheFirstError() {
        let source = RecordingSource(Data(0..<32), failingAt: 8)
        #expect(throws: RecordingSource.Failure.self) {
            _ = try source.read([0..<4, 8..<12, 16..<20])
        }
        #expect(source.recorded == [0..<4, 8..<12])
    }

    @Test func onlyAFileURLNamesALocalFile() throws {
        let url = try #require(URL(string: "https://example.com/clip.insv"))
        #expect(throws: SphericalInputError.nonFileURL) { _ = try LocalSphericalByteSource(url: url) }
    }

    @Test func aSourceCanBeUsedFromAnotherTask() async throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("trimly360-\(UUID().uuidString)")
        try Data([1, 2, 3]).write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }
        let sources: [any SphericalByteSource] = [try LocalSphericalByteSource(url: url), SphericalDataSource(Data([1, 2, 3]))]
        for source in sources {
            let read = try await Task.detached { try source.read(at: 1, count: 2) }.value
            #expect(Array(read) == [2, 3])
        }
    }
}
