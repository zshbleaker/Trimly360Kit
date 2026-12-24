//
//  SphericalClipViewKind.swift
//  Trimly360Kit
//
//  What a list of clips says about the view of each: whether it looks its own
//  way. Pure logic.
//

import Foundation

/// Whether a clip looks its own way, for marking it in a list.
public nonisolated enum SphericalClipViewKind: Hashable, Sendable {
    /// The clip has its own constant view.
    case ownView
    /// The clip has its own path with a recorded motion.
    case motion

    /// The kind of a clip; nil when there is nothing to mark.
    ///
    /// That is a clip without a path of its own, or whose path over its range is
    /// the same as following the file's. A still always has a constant view of
    /// its own, so that it comes out the same however the file's path turns
    /// later: only a motion marks it.
    ///
    /// - Parameters:
    ///   - path: The clip's own path, if it has one.
    ///   - filePath: The path of the video as a whole.
    ///   - start: One end of the clip's range, in seconds.
    ///   - end: The other end.
    ///   - isScreenshot: Whether the clip is a still.
    public init?(
        path: SphericalViewPath?,
        filePath: SphericalViewPath,
        start: Double,
        end: Double,
        isScreenshot: Bool
    ) {
        guard let path else { return nil }
        let range = min(start, end)...max(start, end)
        let own = path.slice(range)
        if own == filePath.slice(range) { return nil }
        if !own.isConstant {
            self = .motion
        } else if isScreenshot {
            return nil
        } else {
            self = .ownView
        }
    }
}
