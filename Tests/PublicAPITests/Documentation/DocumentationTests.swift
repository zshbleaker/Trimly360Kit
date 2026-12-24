//
//  DocumentationTests.swift
//  PublicAPITests
//
//  The Swift that the README and the documentation show is Swift that compiles:
//  every block of it stands, line for line, in a test of this target.
//

import Foundation
import Testing

private let root: URL = {
    var url = URL(filePath: #filePath)
    for _ in 0..<4 { url.deleteLastPathComponent() }  // Documentation, the target, Tests, the package
    return url
}()

private let catalog = "Sources/Trimly360Kit/Trimly360Kit.docc"

@Suite("Code in the documentation")
struct DocumentationTests {
    static let documents = ["README.md", "Examples/VideoInspector/README.md"]
        + ((try? FileManager.default.contentsOfDirectory(atPath: root.appending(path: catalog).path)) ?? [])
            .filter { $0.hasSuffix(".md") }.sorted().map { "\(catalog)/\($0)" }

    /// The lines without their indentation, which differs between a block and its source.
    private static func lines(_ text: String) -> [String] {
        text.split(separator: "\n", omittingEmptySubsequences: false).map { $0.trimmingCharacters(in: .whitespaces) }
    }

    private static func text(_ url: URL) throws -> [String] {
        lines(try String(contentsOf: url, encoding: .utf8))
    }

    /// The Swift blocks of a document, without the one that shows the manifest.
    private static func blocks(of document: String) throws -> [[String]] {
        var blocks: [[String]] = []
        var block: [String]?
        for line in try text(root.appending(path: document)) {
            if line == "```swift" {
                block = []
            } else if line == "```", let finished = block {
                if !finished.contains(where: { $0.contains(".package(url:") }) { blocks.append(finished) }
                block = nil
            } else {
                block?.append(line)
            }
        }
        return blocks
    }

    private static func sources() throws -> [[String]] {
        let tests = root.appending(path: "Tests/PublicAPITests")
        let names = try FileManager.default.subpathsOfDirectory(atPath: tests.path)
        return try names.filter { $0.hasSuffix(".swift") }.map { try text(tests.appending(path: $0)) }
    }

    @Test("every block of Swift is part of a test", arguments: documents)
    func blocksAreCompiled(document: String) throws {
        let sources = try Self.sources()
        for block in try Self.blocks(of: document) {
            let isFound = sources.contains { source in
                source.indices.contains { source[$0...].starts(with: block) }
            }
            #expect(isFound, "\(document) shows code that is in no test:\n\(block.joined(separator: "\n"))")
        }
    }

    @Test("the documents do show code")
    func showsCode() throws {
        #expect(Self.documents.count > 5)
        #expect(try Self.documents.flatMap(Self.blocks).count >= 10)
    }
}
