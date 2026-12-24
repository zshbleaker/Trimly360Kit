//
//  SphericalViewPath+Budget.swift
//  Trimly360Kit
//
//  A key budget for paths that are stored or sent. `recordingMaximumKeys` bounds
//  one recorded run, and a path may gather many runs; a key is about 50 bytes of
//  JSON.
//
//  Two limits, applied only when the caller asks (`fitting(_:otherKeys:)`), never
//  silently:
//
//  - a path targets `maximumKeysPerPath` keys;
//  - the paths of one file (its own and its clips') keep about
//    `maximumKeysPerRecord` between them: a path being written may use what
//    the others leave, but is always allowed `minimumKeysPerPath`. A
//    write only ever coarsens the path it writes — the neighbours keep what
//    they show.
//
//  Over its allowance a path is simplified again at a widening angular
//  tolerance (`simplified(toleranceDegrees:maximumKeys:)`): its motion is
//  kept to the coarser tolerance, its first and last key and every hold stay.
//
//  Pure logic: Foundation only.
//

import Foundation

nonisolated extension SphericalViewPath {
    /// The target for one stored path: about 100 KB of record.
    static var maximumKeysPerPath: Int { 2_000 }
    /// The keys the paths of one file keep between them, about 300 KB: well
    /// within a CloudKit record's 1 MB.
    static var maximumKeysPerRecord: Int { 6_000 }
    /// What a path being written keeps at least when the others use up the
    /// record's budget.
    static var minimumKeysPerPath: Int { 200 }

    /// How many keys a path being written may keep when the file's other
    /// paths already hold `otherKeys`.
    static func keyAllowance(otherKeys: Int) -> Int {
        min(maximumKeysPerPath, max(minimumKeysPerPath, maximumKeysPerRecord - otherKeys))
    }

    /// Aim for `maximumKeys` by widening the tolerance. Hold boundaries
    /// survive even when they alone exceed the target.
    func fitted(maximumKeys: Int) -> SphericalViewPath {
        guard keys.count > maximumKeys else { return self }
        return simplified(toleranceDegrees: 0, maximumKeys: maximumKeys)
    }

    /// `paths` coarsened, where they have to be, so that all paths of one file
    /// stay small enough to store together: about 2000 keys each and 6000
    /// between them, but never less than 200 for one. A path within its share is
    /// unchanged; keys that hold always stay, even when they alone exceed it.
    ///
    /// - Parameters:
    ///   - paths: The paths about to be stored, in order of precedence.
    ///   - otherKeys: How many keys the file's other paths have.
    /// - Returns: One path for each of `paths`, in the same order.
    public static func fitting(_ paths: [SphericalViewPath], otherKeys: Int) -> [SphericalViewPath] {
        var used = otherKeys
        return paths.map { path in
            let fitted = path.fitted(maximumKeys: keyAllowance(otherKeys: used))
            used += fitted.keys.count
            return fitted
        }
    }
}
