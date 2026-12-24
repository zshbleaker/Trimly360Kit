//
//  SphericalBudgetPath.swift
//  Trimly360KitTests
//
//  A long path for the tests of the key budget.
//

import Foundation
@testable import Trimly360Kit

/// A hand-drag-like path of `count` keys a frame apart (it cannot be
/// simplified away without error: the yaw sweeps back and forth).
nonisolated func sphericalBudgetPath(count: Int, offset: Double = 0, phase: Double = 0) -> SphericalViewPath {
    SphericalViewPath(keys: (0..<count).map { index in
        .init(
            time: offset + Double(index) / 30,
            view: SphericalView(
                yawDegrees: 60 * sin(Double(index) * 0.05 + phase),
                pitchDegrees: 20 * cos(Double(index) * 0.031 + phase)
            ),
            easesToNext: true
        )
    })!
}
