//
//  SphericalComposition+Playing.swift
//  Trimly360Kit
//
//  The composition a player shows: the viewport of a live view, at the frame rate of
//  the source, which a preview may draw in its place. It stands here and not beside
//  the one that writes, because the stitch knows nothing of previews.
//

import AVFoundation
import Foundation

nonisolated extension SphericalComposition {
    /// The video composition that plays `playable`: the view of `liveView` at each
    /// frame's time, at the frame rate of the source.
    ///
    /// It is made for playing. It renders at the output's size, and a lens without
    /// frames is black. Write a file, or a still that has to look like one, with
    /// ``videoComposition(for:rendering:through:exportTimeRange:renderSize:configuring:)``.
    ///
    /// - Parameters:
    ///   - playable: The asset from ``playableAsset(from:layout:audio:)``.
    ///   - layout: The layout probed from the same file.
    ///   - liveView: The view and the stabilization, read again for every frame.
    ///   - previewFrames: The frames of a preview that draws itself. While a surface
    ///     draws from them, the composition stitches nothing. Without them it stitches
    ///     every frame, and a drag trails by a quarter of a second.
    ///   - renderSize: The size of the output in pixels, 16:9; made even.
    ///   - makeConfiguration: Asked once, before this returns, how to colour the
    ///     output. ``SphericalRenderConfiguration/sourceColor`` keeps the colour of the
    ///     source.
    /// - Throws: ``SphericalCompositionError``, what `makeConfiguration` throws, and
    ///   what AVFoundation throws when it cannot load the tracks. A frame that
    ///   cannot be rendered later fails the player item with a
    ///   ``SphericalCompositorError``.
    public static func videoComposition(
        for playable: AVAsset,
        layout: SphericalLayout,
        liveView: any SphericalViewSource,
        previewFrames: SphericalPreviewFrames? = nil,
        renderSize: CGSize,
        configuration makeConfiguration: SphericalRenderConfiguration.Provider
    ) async throws -> AVVideoComposition {
        try await compose(
            playable, layout: layout, view: liveView, target: SphericalViewportTarget(), receiver: previewFrames,
            supersamples: false, renderSize: renderSize, configuration: makeConfiguration
        )
    }
}
