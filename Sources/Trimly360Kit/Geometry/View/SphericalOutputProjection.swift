//
//  SphericalOutputProjection.swift
//  Trimly360Kit
//
//  Where the pixels of an output look: through the viewport of one view, or at
//  the whole sphere. What an export mode asks for and the stitch renders.
//

import Foundation

/// What every output pixel of a render looks in: the viewport of a view, or
/// the whole sphere.
nonisolated enum SphericalOutputProjection: Hashable, Sendable {
    /// `halfWidthScale` narrows or widens the viewport's plane for a frame of
    /// another aspect (`SphericalExportMode.viewportTangentScale`: a 9:16
    /// reframe is the centre of the 16:9 view). It belongs to the render, not to
    /// the view, which is what a path stores.
    case viewport(SphericalView, halfWidthScale: Double = 1)
    case equirectangular

    /// The viewport's mapping from pixels to rays; nil for the whole sphere.
    var viewportProjection: ViewportProjection? {
        guard case let .viewport(view, halfWidthScale) = self else { return nil }
        return view.projection.scalingHalfWidth(by: halfWidthScale)
    }
}
