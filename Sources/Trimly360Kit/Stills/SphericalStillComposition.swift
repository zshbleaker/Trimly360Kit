//
//  SphericalStillComposition.swift
//  Trimly360Kit
//
//  The stitch for posters, filmstrips, analysis and file icons. Each reader owns
//  its composition and view box (the CIContext is shared); lens tracks are
//  included even when disabled in the camera file, and audio is never read.
//

import AVFoundation
import CoreGraphics
import Foundation

/// Reads stills from a 360° video.
public nonisolated enum SphericalStillComposition {
    /// The largest 16:9 frame inside `box`, in whole units.
    public static func viewportSize(fitting box: CGSize) -> CGSize {
        let preview = SphericalComposition.previewRenderSize
        return viewportSize(fitting: box, aspect: preview.width / preview.height)
    }

    /// The longest edge of a file icon's bitmap. Past it the system scales the
    /// bitmap up: every pixel more is supersampled from two 3840² lens frames,
    /// in an extension the system kills for its memory.
    static let maximumThumbnailPixels = 1024

    /// The size of a file icon, for a thumbnail extension that must stay within a
    /// small memory limit.
    ///
    /// - Parameters:
    ///   - box: The size asked for, in points.
    ///   - scale: Pixels per point.
    /// - Returns: The 16:9 frame in points, which the system lays out, and the
    ///   bitmap to render for it, no longer than 1024 pixels.
    public static func thumbnailSize(fitting box: CGSize, scale: CGFloat) -> (points: CGSize, pixels: CGSize) {
        let points = viewportSize(fitting: box)
        let pixels = CGSize(width: points.width * scale, height: points.height * scale)
        let limit = CGFloat(maximumThumbnailPixels)
        guard max(pixels.width, pixels.height) > limit else { return (points, pixels) }
        return (points, viewportSize(fitting: CGSize(width: limit, height: limit)))
    }

    /// The largest frame of `aspect` (width over height) inside `box`, in whole
    /// units.
    public static func viewportSize(fitting box: CGSize, aspect: Double) -> CGSize {
        let width = max(2, min(box.width, box.height * aspect))
        return CGSize(width: width.rounded(), height: (width / aspect).rounded())
    }

    /// An asset and a video composition to read stills with, by an
    /// `AVAssetImageGenerator` or an `AVAssetReader`.
    ///
    /// The frames are supersampled, and levelled as `context` says: by default as
    /// the file is, a GoPro's by the gravity at their own times.
    ///
    /// - Parameters:
    ///   - asset: The asset of the original file.
    ///   - spec: What the stills are of: ``SphericalRenderSpec/frameSpec``.
    ///   - context: How they are levelled. It may read the file's telemetry before
    ///     this returns.
    ///   - views: Where they look.
    ///   - size: The size of a frame in pixels
    ///     (``viewportSize(fitting:aspect:)`` with the
    ///     ``SphericalFrameViews/frameAspect`` of `views`, or an atlas's own size).
    ///   - configuration: How to colour the output; nil keeps the colour of the
    ///     source.
    /// - Returns: The asset to read, which is not `asset`, and the composition for
    ///   it.
    /// - Throws: As ``SphericalComposition/videoComposition(for:layout:liveView:equirectangular:viewportTangentScale:atlas:previewFrames:supersamples:exportTimeRange:renderSize:configuration:)``.
    public static func stitch(
        from asset: AVAsset,
        spec: SphericalFrameSpec,
        context: SphericalStillContext,
        views: SphericalFrameViews,
        size: CGSize,
        configuration: SphericalRenderConfiguration.Provider? = nil
    ) async throws -> (asset: AVAsset, composition: AVVideoComposition) {
        let playable = try await SphericalComposition.playableAsset(from: asset, layout: spec.layout, audio: .none)
        let liveView = views.liveView()
        liveView.motion = await context.motion(for: spec.layout)
        let composition = try await SphericalComposition.videoComposition(
            for: playable,
            layout: spec.layout,
            liveView: liveView,
            viewportTangentScale: views.viewportTangentScale,
            atlas: views.atlas,
            supersamples: true,
            renderSize: size,
            configuration: configuration
        )
        return (playable, composition)
    }

    /// The first frame of a 360° video, straight ahead, levelled, in SDR.
    ///
    /// It is exactly the first frame: neither a later key frame nor an unstitched
    /// lens is ever returned in its place.
    ///
    /// - Parameters:
    ///   - asset: The asset of the original file.
    ///   - layout: The layout probed from the same file.
    ///   - maximumSize: The box the 16:9 picture has to fit, in pixels.
    ///   - configuration: How to colour the picture before it becomes SDR; nil keeps
    ///     the colour of the source.
    /// - Throws: ``SphericalCompositionError``, `CancellationError`, and what
    ///   AVFoundation throws when the frame cannot be decoded.
    public static func frontThumbnail(
        from asset: AVAsset,
        layout: SphericalLayout,
        maximumSize: CGSize,
        configuration: SphericalRenderConfiguration.Provider? = nil
    ) async throws -> CGImage {
        let size = viewportSize(fitting: maximumSize)
        let stitch = try await stitch(
            from: asset, spec: .init(layout: layout), context: .none, views: .fixed(.front), size: size,
            configuration: configuration
        )
        // Safety: configured here and never changed afterwards. The one other
        // use is `cancelAllCGImageGeneration`, which any thread may call.
        nonisolated(unsafe) let generator = AVAssetImageGenerator(asset: stitch.asset)
        generator.videoComposition = stitch.composition
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = size
        generator.dynamicRangePolicy = .forceSDR
        generator.requestedTimeToleranceBefore = .zero
        generator.requestedTimeToleranceAfter = .zero
        // `image(at:)` keeps decoding when its task is cancelled.
        return try await withTaskCancellationHandler {
            try Task.checkCancellation()
            return try await generator.image(at: .zero).image
        } onCancel: {
            generator.cancelAllCGImageGeneration()
        }
    }
}
