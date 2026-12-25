//
//  SystemFrameworksTests.swift
//  Trimly360KitTests
//
//  The library stands on the system's frameworks alone. Read from its sources, as
//  a module that is only there on the machine of whoever added it would build.
//

#if os(macOS)
import Foundation
import Testing

@Suite("System frameworks")
struct SystemFrameworksTests {
    private static let known: Set<String> = [
        "CoreFoundation", "AVFoundation", "AppKit", "CoreGraphics", "CoreImage", "CoreMedia", "CoreVideo", "CryptoKit", "Darwin", "Dispatch",
        "Foundation", "IOSurface", "Metal", "Observation", "QuartzCore", "SwiftUI", "Synchronization", "os", "simd",
    ]

    @Test("only the rendering engine may import the shared media module")
    func imports() throws {
        let sources = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Sources")
        let files = try #require(FileManager.default.enumerator(at: sources, includingPropertiesForKeys: nil))
            .compactMap { $0 as? URL }.filter { $0.pathExtension == "swift" }
        #expect(files.count > 50)
        for file in files {
            for line in try String(contentsOf: file, encoding: .utf8).split(separator: "\n") {
                let words = line.split(separator: " ")
                guard let at = words.firstIndex(of: "import"), at + 1 < words.count,
                      words[..<at].allSatisfy({ $0.hasPrefix("@") || ["public", "internal", "private"].contains($0) }) else { continue }
                // `import struct Foundation.Data` names the module after the kind.
                let kinds: Set<Substring> = ["struct", "class", "enum", "protocol", "func", "var", "let", "typealias"]
                let name = kinds.contains(words[at + 1]) ? words[at + 2] : words[at + 1]
                let module = String(name.split(separator: ".")[0])
                if module == "TrimlyMediaKit", file.pathComponents.contains("Trimly360Kit"), !file.pathComponents.contains("TrimlyMediaKit") { continue }
                #expect(Self.known.contains(module), "\(file.lastPathComponent) imports \(module)")
            }
        }
    }
}
#endif
