import Foundation
import Testing
import TrimlyMediaKit

struct MP4ContainerTests {
    private let media = Data([0, 0, 0, 9] + Array("mdat".utf8) + [17])
    private let movie = Data([0, 0, 0, 8] + Array("moov".utf8))

    @Test func rewriteKeepsTheMediaAndSuffix() throws {
        let url = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: url) }
        let suffix = Data([7, 4, 9])
        let original = media + movie + suffix
        try original.write(to: url)
        let changed = try MP4Container.rewriteTail(at: url) { _ in nil }
        #expect(!changed)
        #expect(try Data(contentsOf: url) == original)

        let replacement = Data([0, 0, 0, 16] + Array("moov".utf8) + [0, 0, 0, 8] + Array("free".utf8))
        try MP4Container.rewriteTail(at: url) { bytes in
            #expect(bytes == movie)
            return replacement
        }
        #expect(try Data(contentsOf: url) == media + replacement + suffix)
        try MP4Container.rewriteTail(at: url) { _ in movie }
        #expect(try Data(contentsOf: url) == original)
    }

    @Test func rejectsImpossibleMovieSizes() throws {
        let large = Data([0, 0, 0, 1] + Array("moov".utf8) + [127] + Array(repeating: 255, count: 7))
        let bytes = MediaDataSource(media + large)
        let boxes = try MP4Container.topLevelBoxes(bytes)
        #expect(throws: MP4WriteError.malformed) {
            try MP4Container.rewritableMoov(in: boxes, fileLength: bytes.length)
        }
    }
}
