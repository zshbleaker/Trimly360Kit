//
//  SphericalPathBudgetTests.swift
//  Trimly360KitTests
//

import Testing
@testable import Trimly360Kit

@Suite("Spherical path key budget")
struct SphericalPathBudgetTests {
    private typealias Path = SphericalViewPath
    private let budget = Path.KeyBudget.default

    @Test("a path within its budget is returned as it is")
    func withinBudget() {
        let path = sphericalBudgetPath(count: 300)
        #expect(path.fitted(maximumKeys: 300) == path)
        #expect(path.fitted(maximumKeys: 5_000) == path)
    }

    @Test("a path over its budget keeps its ends and its shape within a widened tolerance")
    func overBudget() {
        let path = sphericalBudgetPath(count: 5_000)
        let fitted = path.fitted(maximumKeys: budget.keysPerPath)
        #expect(fitted.keys.count <= budget.keysPerPath)
        #expect(fitted.keys.first?.time == path.keys.first?.time)
        #expect(fitted.keys.last?.time == path.keys.last?.time)
        // Every original key still reads within a few degrees of where it was.
        let worst = path.keys.map { Path.distanceDegrees(fitted.view(at: $0.time), $0.view) }.max() ?? 0
        #expect(worst <= 5)
    }

    @Test("what the others leave is the allowance, never above the path cap or below the floor")
    func allowance() {
        #expect(budget.allowance(otherKeys: 0) == budget.keysPerPath)
        #expect(budget.allowance(otherKeys: budget.keysPerFile - 500) == 500)
        #expect(budget.allowance(otherKeys: budget.keysPerFile) == budget.minimumKeysPerPath)
        #expect(budget.allowance(otherKeys: 100_000) == budget.minimumKeysPerPath)
    }

    @Test("paths written together share what the others leave, in order")
    func writtenTogether() {
        let fitted = Path.fitting(
            [sphericalBudgetPath(count: 4_000), sphericalBudgetPath(count: 4_000, phase: 1), sphericalBudgetPath(count: 4_000, phase: 2)],
            otherKeys: 0
        )
        #expect(fitted[0].keys.count <= budget.keysPerPath)
        #expect(fitted.map(\.keys.count).reduce(0, +) <= budget.keysPerFile + 2 * budget.minimumKeysPerPath)
        #expect(fitted[2].keys.count <= max(budget.minimumKeysPerPath, budget.keysPerFile - fitted[0].keys.count - fitted[1].keys.count))
    }

    @Test("the default budget is 2000 keys for a path, 6000 for a file and 200 at least")
    func defaultLimits() {
        #expect(budget == Path.KeyBudget(keysPerPath: 2_000, keysPerFile: 6_000, minimumKeysPerPath: 200))
    }

    @Test("a budget of the caller's is the one kept to")
    func ownBudget() {
        let small = Path.KeyBudget(keysPerPath: 100, keysPerFile: 150, minimumKeysPerPath: 20)
        let fitted = Path.fitting(
            [sphericalBudgetPath(count: 400), sphericalBudgetPath(count: 400, phase: 1), sphericalBudgetPath(count: 400, phase: 2)],
            otherKeys: 0, budget: small
        )
        #expect(fitted[0].keys.count <= 100)
        #expect(fitted[1].keys.count <= max(20, 150 - fitted[0].keys.count))
        #expect(fitted[2].keys.count <= max(20, 150 - fitted[0].keys.count - fitted[1].keys.count))
        let large = Path.KeyBudget(keysPerPath: 10_000, keysPerFile: 100_000, minimumKeysPerPath: 200)
        let whole = sphericalBudgetPath(count: 4_000)
        #expect(Path.fitting([whole], otherKeys: 0, budget: large) == [whole])
    }

    @Test("limits and counts that make no sense neither trap nor loop", arguments: [
        Path.KeyBudget(keysPerPath: 0, keysPerFile: 0, minimumKeysPerPath: 0),
        Path.KeyBudget(keysPerPath: -1, keysPerFile: -1, minimumKeysPerPath: -1),
        Path.KeyBudget(keysPerPath: .min, keysPerFile: .min, minimumKeysPerPath: .min),
        Path.KeyBudget(keysPerPath: .max, keysPerFile: .max, minimumKeysPerPath: .max),
        Path.KeyBudget(keysPerPath: 100, keysPerFile: .min, minimumKeysPerPath: .max),
    ])
    func nonsense(limits: SphericalViewPath.KeyBudget) {
        let path = sphericalBudgetPath(count: 300)
        for otherKeys in [Int.min, -1, 0, Int.max] {
            let fitted = Path.fitting([path, path], otherKeys: otherKeys, budget: limits)
            #expect(fitted.count == 2 && fitted.allSatisfy { $0.keys.first?.time == path.keys.first?.time })
            #expect(fitted.allSatisfy { $0.keys.last?.time == path.keys.last?.time && $0.keys.count <= path.keys.count })
        }
        #expect((0...Int.max).contains(limits.allowance(otherKeys: .min)))
    }

    @Test("a path keeps its least even where that is more than the file's budget, within its own limit")
    func leastAndCap() {
        let budget = Path.KeyBudget(keysPerPath: 50, keysPerFile: 10, minimumKeysPerPath: 80)
        #expect(budget.allowance(otherKeys: 0) == 50)
        #expect(budget.allowance(otherKeys: 1_000) == 50)
    }
}
