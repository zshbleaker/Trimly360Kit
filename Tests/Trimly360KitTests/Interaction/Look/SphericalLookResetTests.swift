//
//  SphericalLookResetTests.swift
//  Trimly360KitTests
//

import Testing
@testable import Trimly360Kit

@Suite("Spherical look reset")
struct SphericalLookResetTests {
    @Test("the double tap outside clips answers over a recorded motion too, a clip's does not")
    func overAMotion() throws {
        let moving = try #require(SphericalViewPath(keys: [
            .init(time: 1, view: .front, easesToNext: true),
            .init(time: 2, view: .back, easesToNext: true),
        ]))
        #expect(SphericalLookGesture<Int>.reset(for: .fileDefault, path: moving) == .defaultToFront)
        #expect(SphericalLookGesture<Int>.reset(for: .clip(1), path: moving) == nil, "a clip's recorded motion still needs the menu")
    }
}
