//
//  SphericalFrameViews.swift
//  Trimly360Kit
//
//  What stills and analysis frames look at: one view, a view over time, or
//  several at once.
//

import Foundation

/// The views the frames of a still composition are rendered through.
///
/// They say what is seen, not what a cached still is: that is
/// ``SphericalFrameSpec``.
public nonisolated enum SphericalFrameViews: Hashable, Sendable {
    /// One view, in a 16:9 frame.
    case fixed(SphericalView)
    /// The centre of a 16:9 view in a frame of another shape, with the same
    /// vertical extent.
    case viewport(SphericalView, aspect: ReframedAspect)
    /// A path, read at each frame's time on the source's clock, in a 16:9 frame.
    case path(SphericalViewPath)
    /// The view of whichever clip owns each frame's time, in a 16:9 frame.
    case timeline(SphericalViewTimeline<UUID>)
    /// One view in a square frame at its own horizontal field of view, for
    /// recognising what is in it (``SphericalView/analysisDirections``). A 16:9
    /// frame of a 100° view reaches ±34° up and down at its centre and ±23° at
    /// its edges; a square one reaches ±50°.
    case square(SphericalView)
    /// Several views of each frame, side by side in one picture, each in a
    /// tile of its own: one decode for all of them.
    case atlas(SphericalViewAtlas)

    /// Width over height of the frame these views are rendered in.
    public var frameAspect: Double {
        switch self {
        case .viewport(_, let aspect): return aspect.ratio
        case .square: return 1
        case .atlas(let atlas): return Double(atlas.width) / Double(atlas.height)
        default:
            let preview = SphericalExportMode.previewRenderSize
            return Double(preview.width) / Double(preview.height)
        }
    }

    var viewportTangentScale: Double {
        guard case .viewport(_, let aspect) = self else { return 1 }
        return aspect.viewportTangentScale
    }

    /// Where a composition draws these views.
    var target: any SphericalFrameTarget {
        if let atlas { return SphericalAtlasTarget(atlas: atlas) }
        return SphericalViewportTarget(tangentScale: viewportTangentScale)
    }

    /// The atlas, if the views are one; nil otherwise.
    public var atlas: SphericalViewAtlas? {
        if case .atlas(let atlas) = self { return atlas }
        return nil
    }

    /// The views of a clip: its own path, or the file's when it has none.
    public static func clip(_ clipPath: SphericalViewPath?, defaultPath: SphericalViewPath) -> Self {
        let path = clipPath ?? defaultPath
        return path.isConstant ? .fixed(path.view(at: 0)) : .path(path)
    }

    func liveView() -> LiveSphericalView {
        switch self {
        case .fixed(let view), .square(let view), .viewport(let view, _):
            return LiveSphericalView(view)
        case .atlas(let atlas):
            // Its target looks through the atlas's own views; this one only
            // steadies them.
            return LiveSphericalView(atlas.views.first ?? .front)
        case .path(let path):
            return LiveSphericalView(path)
        case .timeline(let timeline):
            let box = LiveSphericalView(timeline.defaultPath)
            box.timeline = timeline
            return box
        }
    }
}
