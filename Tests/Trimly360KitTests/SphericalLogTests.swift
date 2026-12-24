//
//  SphericalLogTests.swift
//  Trimly360KitTests
//
//  Diagnostics are the caller's to ask for: without a sink nothing is written,
//  and no message is built either.
//

import Synchronization
import Testing
@testable import Trimly360Kit

@Suite("Spherical log", .serialized)
struct SphericalLogTests {
    @Test("messages go to the sink, and nowhere without one")
    func sink() {
        defer { SphericalLog.setSink(nil) }
        let built = Mutex(0), received = Mutex<[String]>([])
        func message(_ text: String) -> String {
            built.withLock { $0 += 1 }
            return text
        }
        SphericalLog.setSink(nil)
        SphericalLog.write(.error, category: .media, message("nobody listens"))
        #expect(built.withLock { $0 } == 0)

        SphericalLog.setSink { level, category, text in
            guard text.hasPrefix("log test") else { return }
            received.withLock { $0.append("\(level) \(category.rawValue) \(text)") }
        }
        SphericalLog.write(.info, category: .export, message("log test"))
        #expect(received.withLock { $0 } == ["info export log test"])
    }
}
