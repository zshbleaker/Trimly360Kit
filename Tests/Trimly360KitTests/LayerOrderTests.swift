//
//  LayerOrderTests.swift
//  Trimly360KitTests
//
//  The folders of the library depend on each other in one direction only, so
//  that reading a file and computing geometry know nothing of paths, exports,
//  drawing or gestures. One module compiles whatever names what, so the order is
//  held here, read from the sources.
//

#if os(macOS)
import Foundation
import Testing

/// A file that names a type its folder may not use.
private struct Use: Hashable {
    /// Relative to the sources of the library.
    let file: String
    let type: String
}

private struct Source {
    /// Relative to the sources of the library.
    let path: String
    /// Without comments and string literals.
    let code: String

    var folder: String? { path.contains("/") ? String(path.prefix { $0 != "/" }) : nil }

    /// The identifiers in it, and each `Outer.Inner` pair of them.
    var names: Set<String> {
        var names: Set<String> = []
        for chain in code.matches(of: #/[A-Za-z_]\w*(?:\.[A-Za-z_]\w*)*/#) {
            let parts = chain.output.split(separator: ".")
            names.formUnion(parts.map(String.init))
            names.formUnion(zip(parts, parts.dropFirst()).map { "\($0).\($1)" })
        }
        return names
    }
}

@Suite("Order of the layers")
struct LayerOrderTests {
    /// For each folder, the others whose types it may name. `CONTRIBUTING.md`
    /// has the same table.
    private static let mayUse: [String: Set<String>] = {
        let drawing: Set<String> = ["Geometry", "Model", "Motion", "Path", "Export", "Rendering"]
        return [
            "Geometry": [],
            "Model": ["Geometry"],
            "Formats": ["Geometry", "Model"],
            "Motion": ["Geometry", "Model", "Formats"],
            "Probe": ["Geometry", "Model", "Formats"],
            "Path": ["Geometry", "Motion"],
            "Export": ["Geometry", "Model", "Motion", "Path"],
            "Rendering": ["Geometry", "Model", "Motion", "Path", "Export"],
            "Preview": drawing,
            "Stills": drawing,
            "Interaction": drawing.union(["Preview"]),
            "Apple": ["Geometry", "Model", "Formats", "Motion", "Probe"],
        ]
    }()

    /// Any folder may use it, and it is the only file outside of one.
    private static let freeFile = "SphericalLog.swift"

    /// What the stitch still knows of the layers above it, until it is handed
    /// what it needs instead. An entry that no longer occurs fails the test:
    /// delete it. None is added.
    private static let exceptions: Set<Use> = [
        Use(file: "Rendering/SphericalComposition.swift", type: "SphericalPreviewFrames"),
        Use(file: "Rendering/SphericalComposition.swift", type: "SphericalViewAtlas"),
        Use(file: "Rendering/SphericalCompositor.swift", type: "SphericalImmersiveCanvas"),
        Use(file: "Rendering/SphericalCompositor.swift", type: "SphericalPreviewFrames"),
        Use(file: "Rendering/SphericalCompositor.swift", type: "SphericalPreviewRenderer"),
        Use(file: "Rendering/SphericalCompositor.swift", type: "SphericalViewAtlas"),
        Use(file: "Rendering/SphericalFrameRecipe.swift", type: "SphericalLensTextures"),
        Use(file: "Rendering/SphericalFrameRecipe.swift", type: "SphericalViewAtlas"),
    ]

    private static func sources() throws -> [Source] {
        let root = URL(filePath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appending(path: "Sources/Trimly360Kit")
        // In one pass from the left, so that `//` in a string and a quote in a comment are neither.
        let commentOrString = #/\/\/[^\n]*|\/\*[\s\S]*?\*\/|"""[\s\S]*?"""|"(?:\\.|[^"\\\n])*"/#
        return try FileManager.default.subpathsOfDirectory(atPath: root.path)
            .filter { $0.hasSuffix(".swift") }.sorted()
            .map { path in
                let text = try String(contentsOf: root.appending(path: path), encoding: .utf8)
                return Source(path: path, code: text.replacing(commentOrString, with: " "))
            }
    }

    /// The folder that declares each type another file can name: top-level types
    /// by name, and types that an extension adds as `Outer.Inner`, and by their
    /// own name too where no other type has it.
    private static func declarations(in sources: [Source]) -> [String: String] {
        let type = #/^\s*(?:@\w+(?:\([^)]*\))?\s+)*((?:(?:public|package|internal|private|fileprivate|nonisolated|final|indirect)\s+)*)(?:struct|class|enum|protocol|actor|typealias)\s+([A-Z]\w*)/#
        let opening = #/\bextension\s+([A-Za-z_][\w.]*)/#
        var folders: [String: String] = [:]
        var added: [(outer: String, inner: String, folder: String)] = []
        var count: [String: Int] = [:]
        for source in sources {
            var depth = 0
            var extended: String?
            for line in source.code.split(separator: "\n") {
                if depth == 0, let match = line.firstMatch(of: opening) { extended = String(match.1) }
                if let match = line.firstMatch(of: type) {
                    let name = String(match.2)
                    count[name, default: 0] += 1
                    if !match.1.contains("private"), let folder = source.folder {
                        if depth == 0 {
                            folders[name] = folder
                        } else if depth == 1, let extended {
                            added.append((extended, name, folder))
                        }
                    }
                }
                let closing = line.count { $0 == "}" }
                depth += line.count { $0 == "{" } - closing
                if depth == 0, closing > 0 { extended = nil }
            }
        }
        for (outer, inner, folder) in added {
            folders["\(outer).\(inner)"] = folder
            if count[inner] == 1 { folders[inner] = folder }
        }
        return folders
    }

    @Test("every folder of the library has a line in the table")
    func everyFolderIsListed() throws {
        let sources = try Self.sources()
        #expect(sources.count > 50)
        #expect(Set(sources.compactMap(\.folder)) == Set(Self.mayUse.keys))
        #expect(sources.filter { $0.folder == nil }.map(\.path) == [Self.freeFile])
    }

    @Test("the table has no cycle")
    func tableIsAnOrder() {
        var left = Self.mayUse
        // Take away, again and again, a folder that uses none of those left.
        while let next = left.first(where: { $0.value.isDisjoint(with: left.keys) }) { left[next.key] = nil }
        #expect(left.isEmpty, "these folders use each other in a circle, or a folder in one: \(left.keys.sorted())")
    }

    @Test("no file names a type of a folder that its own may not use")
    func noFileBreaksTheOrder() throws {
        let sources = try Self.sources()
        let declarations = Self.declarations(in: sources)
        #expect(declarations.count > 100)
        var found: Set<Use> = []
        for source in sources {
            // The free file has no folder, and may use none.
            let allowed = source.folder.map { (Self.mayUse[$0] ?? []).union([$0]) } ?? []
            for name in source.names.sorted() {
                guard let home = declarations[name], !allowed.contains(home) else { continue }
                let use = Use(file: source.path, type: name)
                found.insert(use)
                if !Self.exceptions.contains(use) {
                    Issue.record("\(source.path) names \(name) of \(home)/, which \(source.folder ?? source.path) may not use")
                }
            }
        }
        for gone in Self.exceptions.subtracting(found) {
            Issue.record("\(gone.file) no longer names \(gone.type) against the order: delete the exception")
        }
    }
}
#endif
