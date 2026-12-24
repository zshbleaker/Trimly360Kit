//
//  SphericalGolden.swift
//  Trimly360KitTests
//
//  Frozen reference data belongs only to the test target. Set
//  TRIMLY_360_RECORD=1 to write candidates to a temporary directory.
//  Recording still checks the original fixtures.
//

#if os(macOS)
import Foundation

nonisolated enum SphericalGolden {
    static func stored(_ name: String) throws -> Data {
        guard let file = Bundle.module.url(forResource: name, withExtension: nil, subdirectory: "Spherical360Baseline")
        else { throw CocoaError(.fileNoSuchFile, userInfo: [NSFilePathErrorKey: name]) }
        return try Data(contentsOf: file)
    }

    static func record(_ data: @autoclosure () throws -> Data, _ name: String) throws {
        guard ProcessInfo.processInfo.environment["TRIMLY_360_RECORD"] == "1" else { return }
        let out = FileManager.default.temporaryDirectory.appendingPathComponent("Spherical360Baseline", isDirectory: true)
        try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
        try data().write(to: out.appendingPathComponent(name))
        print("recorded \(out.appendingPathComponent(name).path)")
    }
}
#endif
