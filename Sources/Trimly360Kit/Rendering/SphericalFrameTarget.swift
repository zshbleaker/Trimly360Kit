//
//  SphericalFrameTarget.swift
//  Trimly360Kit
//
//  Where the pixels of one output frame look: the viewport of the view at its time,
//  or the whole sphere. A composition holds one of these, and neither its
//  instruction nor the compositor asks which: another kind of output, such as
//  several views side by side (`SphericalAtlasTarget`), is another type.
//

import CoreVideo
import Foundation

/// Where a composition draws its frames.
nonisolated protocol SphericalFrameTarget: Sendable {
    /// Draws the frame of composition time `seconds` with `recipe` into all of `output`,
    /// a buffer from a pool that still holds an earlier frame. `view` says where it
    /// looks, if this follows a view, and what steadies it.
    func draw(
        _ lenses: SphericalLensTextures, with recipe: SphericalFrameRecipe, through view: any SphericalViewSource,
        at seconds: Double, into output: CVPixelBuffer
    ) throws
}

/// The picture a view shows at each time.
nonisolated struct SphericalViewportTarget: SphericalFrameTarget, Hashable {
    /// Applied to the viewport's half width (`ViewportProjection.scalingHalfWidth`): 1
    /// in a player, the aspect of a narrower reframe against 16:9 in an export.
    var tangentScale: Double = 1

    func draw(
        _ lenses: SphericalLensTextures, with recipe: SphericalFrameRecipe, through view: any SphericalViewSource,
        at seconds: Double, into output: CVPixelBuffer
    ) throws {
        try recipe.render(
            lenses, through: .viewport(view.view(at: seconds).normalized, halfWidthScale: tangentScale),
            at: seconds, motion: view.motion, into: output
        )
    }
}

/// The whole sphere, equirectangular, wherever the view looks.
nonisolated struct SphericalWholeSphereTarget: SphericalFrameTarget, Hashable {
    func draw(
        _ lenses: SphericalLensTextures, with recipe: SphericalFrameRecipe, through view: any SphericalViewSource,
        at seconds: Double, into output: CVPixelBuffer
    ) throws {
        try recipe.render(lenses, through: .equirectangular, at: seconds, motion: view.motion, into: output)
    }
}
