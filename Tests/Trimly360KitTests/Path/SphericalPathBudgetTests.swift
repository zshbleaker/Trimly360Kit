//
//  SphericalPathBudgetTests.swift
//  Trimly360KitTests
//

import Testing
@testable import Trimly360Kit

@Suite("Spherical path key budget")
struct SphericalPathBudgetTests {
    private typealias Path = SphericalViewPath

    @Test("a path within its budget is returned as it is")
    func withinBudget() {
        let path = sphericalBudgetPath(count: 300)
        #expect(path.fitted(maximumKeys: 300) == path)
        #expect(path.fitted(maximumKeys: 5_000) == path)
    }

    @Test("a path over its budget keeps its ends and its shape within a widened tolerance")
    func overBudget() {
        let path = sphericalBudgetPath(count: 5_000)
        let fitted = path.fitted(maximumKeys: Path.maximumKeysPerPath)
        #expect(fitted.keys.count <= Path.maximumKeysPerPath)
        #expect(fitted.keys.first?.time == path.keys.first?.time)
        #expect(fitted.keys.last?.time == path.keys.last?.time)
        // Every original key still reads within a few degrees of where it was.
        let worst = path.keys.map { Path.distanceDegrees(fitted.view(at: $0.time), $0.view) }.max() ?? 0
        #expect(worst <= 5)
    }

    @Test("what the others leave is the allowance, never above the path cap or below the floor")
    func allowance() {
        #expect(Path.keyAllowance(otherKeys: 0) == Path.maximumKeysPerPath)
        #expect(Path.keyAllowance(otherKeys: Path.maximumKeysPerRecord - 500) == 500)
        #expect(Path.keyAllowance(otherKeys: Path.maximumKeysPerRecord) == Path.minimumKeysPerPath)
        #expect(Path.keyAllowance(otherKeys: 100_000) == Path.minimumKeysPerPath)
    }

    @Test("paths written together share what the others leave, in order")
    func writtenTogether() {
        let fitted = Path.fitting(
            [sphericalBudgetPath(count: 4_000), sphericalBudgetPath(count: 4_000, phase: 1), sphericalBudgetPath(count: 4_000, phase: 2)],
            otherKeys: 0
        )
        #expect(fitted[0].keys.count <= Path.maximumKeysPerPath)
        #expect(fitted.map(\.keys.count).reduce(0, +) <= Path.maximumKeysPerRecord + 2 * Path.minimumKeysPerPath)
        #expect(fitted[2].keys.count <= max(Path.minimumKeysPerPath, Path.maximumKeysPerRecord - fitted[0].keys.count - fitted[1].keys.count))
    }
}
