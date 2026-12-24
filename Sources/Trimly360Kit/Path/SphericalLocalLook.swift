//
//  SphericalLocalLook.swift
//  Trimly360Kit
//
//  Looking around that is not an edit. Where no clip is, the picture turns freely
//  through `outsideClips`, which a caller need not save. Someone who may not edit
//  a clip can still look around in it: a local view of that clip (`clips`), shown
//  in its place.
//
//  `SphericalViewTimeline.overlaid(by:)` is the timeline to show: the file's,
//  with this on top. There `defaultPath` is only what shows where no clip is — a
//  clip that follows the file's path has it written out as its own, so a look
//  outside clips never moves what a clip shows (and a drag inside such a clip
//  starts from what it showed).
//
//  Pure logic: Foundation only.
//

import Foundation

/// Looking around without editing: what one viewer sees, on top of what the
/// timeline says.
public nonisolated struct SphericalLocalLook<ID: Hashable & Sendable>: Hashable, Sendable {
    /// What a look can be in place of.
    public typealias Target = SphericalViewTimeline<ID>.Target

    /// What the picture shows where no clip is; nil shows the file's path.
    public var outsideClips: SphericalViewPath?
    /// The viewer's own look inside a clip, in place of the clip's path.
    public var clips: [ID: SphericalViewPath] = [:]

    /// A look; without arguments, none.
    public init(outsideClips: SphericalViewPath? = nil, clips: [ID: SphericalViewPath] = [:]) {
        self.outsideClips = outsideClips
        self.clips = clips
    }

    /// Takes in what is only a look and gives back what is an edit.
    ///
    /// - Parameters:
    ///   - changes: The paths a drag or a recording changed
    ///     (``SphericalViewTimeline/changedPaths(since:)``). The one outside of
    ///     clips is always a look.
    ///   - clipsToo: Whether the clips' are looks as well, because the viewer may
    ///     not edit them.
    /// - Returns: The clips' paths to commit.
    public mutating func absorb(_ changes: [Target: SphericalViewPath], clipsToo: Bool) -> [Target: SphericalViewPath] {
        var rest: [Target: SphericalViewPath] = [:]
        for (target, path) in changes {
            switch target {
            case .fileDefault:
                outsideClips = path
            case let .clip(id) where clipsToo:
                clips[id] = path
            case .clip:
                rest[target] = path
            }
        }
        return rest
    }
}

nonisolated extension SphericalViewTimeline {
    /// The timeline to show with `local` on top: every clip shows
    /// its own path — a local view of it first, else its own, else the file's
    /// written out — and `defaultPath` is what shows where no clip is: the
    /// local outside look, else the file's. A local view of a clip that is
    /// gone is ignored.
    public func overlaid(by local: SphericalLocalLook<ID>) -> Self {
        var shown = self
        for index in shown.entries.indices {
            let id = shown.entries[index].id
            shown.entries[index].path = local.clips[id] ?? shown.entries[index].path ?? defaultPath
        }
        if let outside = local.outsideClips { shown.defaultPath = outside }
        return shown
    }
}
