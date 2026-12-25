//
//  SphericalViewPath+Budget.swift
//  Trimly360Kit
//
//  A key budget for paths that are stored or sent. `recordingMaximumKeys` bounds
//  one recorded run, and a path may gather many runs; a key is about 50 bytes of
//  JSON.
//
//  A `KeyBudget` has two limits, applied only when the caller asks
//  (`fitting(_:otherKeys:budget:)`), never silently:
//
//  - a path targets `keysPerPath` keys;
//  - the paths of one file (its own and its clips') keep about `keysPerFile`
//    between them: a path being written may use what the others leave, but is
//    always allowed `minimumKeysPerPath`. A write only ever coarsens the path it
//    writes — the neighbours keep what they show.
//
//  Over its allowance a path is simplified again at a widening angular
//  tolerance (`simplified(toleranceDegrees:maximumKeys:)`): its motion is
//  kept to the coarser tolerance, its first and last key and every hold stay.
//
//  Pure logic: Foundation only.
//

import Foundation

nonisolated extension SphericalViewPath {
    /// How many keys the paths of one file keep when they are stored.
    ///
    /// The default is about 100 KB of JSON for one path and 300 KB for a file,
    /// which leaves room in a store that limits one record to about a megabyte,
    /// as many databases and sync services do. A caller with more or less room
    /// sets its own limits.
    ///
    /// No limits make a path lose its first or last key or a hold, so a path can
    /// stay over limits that are very small, or zero or less.
    public nonisolated struct KeyBudget: Hashable, Sendable {
        /// The keys one path keeps at most.
        public var keysPerPath: Int
        /// The keys the paths of one file keep between them.
        public var keysPerFile: Int
        /// What a path being written may keep also when the others have used up
        /// ``keysPerFile``; ``keysPerPath`` still caps it.
        public var minimumKeysPerPath: Int

        /// A budget; without arguments, the default: 2000, 6000 and 200.
        public init(keysPerPath: Int = 2_000, keysPerFile: Int = 6_000, minimumKeysPerPath: Int = 200) {
            self.keysPerPath = keysPerPath
            self.keysPerFile = keysPerFile
            self.minimumKeysPerPath = minimumKeysPerPath
        }

        /// 2000 keys for a path and 6000 for a file, 200 at least.
        public static let `default` = KeyBudget()

        /// How many keys a path being written may keep when the file's other
        /// paths already hold `otherKeys`.
        func allowance(otherKeys: Int) -> Int {
            // Both at least zero, so that the difference cannot overflow.
            let left = max(0, keysPerFile) - max(0, otherKeys)
            return max(0, min(keysPerPath, max(minimumKeysPerPath, left)))
        }
    }

    /// Aim for `maximumKeys` by widening the tolerance. Hold boundaries
    /// survive even when they alone exceed the target.
    func fitted(maximumKeys: Int) -> SphericalViewPath {
        guard keys.count > maximumKeys else { return self }
        return simplified(toleranceDegrees: 0, maximumKeys: maximumKeys)
    }

    /// `paths` coarsened, where they have to be, so that all paths of one file
    /// stay small enough to store together: within `budget`, by default about
    /// 2000 keys each and 6000 between them, but never less than 200 for one. A
    /// path within its share is unchanged; keys that hold always stay, even when
    /// they alone exceed it.
    ///
    /// - Parameters:
    ///   - paths: The paths about to be stored, in order of precedence.
    ///   - otherKeys: How many keys the file's other paths have.
    ///   - budget: The limits to keep to.
    /// - Returns: One path for each of `paths`, in the same order.
    public static func fitting(
        _ paths: [SphericalViewPath], otherKeys: Int, budget: KeyBudget = .default
    ) -> [SphericalViewPath] {
        var used = max(0, otherKeys)
        return paths.map { path in
            let fitted = path.fitted(maximumKeys: budget.allowance(otherKeys: used))
            let (sum, overflow) = used.addingReportingOverflow(fitted.keys.count)
            used = overflow ? .max : sum
            return fitted
        }
    }
}
