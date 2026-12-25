//
//  SphericalComposition.swift
//  Trimly360Kit
//
//  How a spherical file is played and written: its lens tracks — every one the
//  layout names, enabled or not (DJI disables its second lens, and AVFoundation
//  decodes it only once it is inserted into a composition) — and its audio,
//  gathered into an `AVMutableComposition` that keeps each track's persistent id
//  and timing, so the ids the layout was probed with are the ids the compositor
//  asks for; and the `AVVideoComposition` that renders it through
//  `SphericalCompositor`. How the picture is coloured is the caller's to say
//  (`SphericalRenderConfiguration`); by default it stays the source's.
//
//  There are two ways in. One names every part of a render, for players and
//  readers of all kinds. The other takes the `SphericalRenderSpec` of an export,
//  so that no caller takes it apart by hand and forgets a part; it has no default
//  for what an export has to decide. Both build the same composition.
//

@_spi(Trimly360Kit) import TrimlyMediaKit
import AVFoundation
import CoreImage
import Foundation

/// Why no composition can be made. `description` is plain English for logs. It is
/// no `LocalizedError`: a caller that shows it writes its own sentence.
public nonisolated enum SphericalCompositionError: Error, CustomStringConvertible {
    /// The layout names a video track the asset does not have: they are not of
    /// the same file.
    case missingTrack(CMPersistentTrackID)
    /// The asset has no video.
    case noVideoTrack
    /// The device cannot run the stitch: it has no Metal, or none that can compile
    /// the kernels. Probing a file does not find this out.
    case kernelUnavailable

    public var description: String {
        switch self {
        case let .missingTrack(id): "spherical layout names video track \(id), which the asset does not have"
        case .noVideoTrack: "spherical asset has no video track"
        case .kernelUnavailable: "the spherical stitch kernel cannot run on this device"
        }
    }
}

/// Stitches a 360° video with AVFoundation, for playing, exporting or reading
/// frames.
///
/// ```swift
/// let playable = try await SphericalComposition.playableAsset(from: asset, layout: layout)
/// let view = LiveSphericalView()
/// let item = AVPlayerItem(asset: playable)
/// item.videoComposition = try await SphericalComposition.videoComposition(
///     for: playable, layout: layout, liveView: view, renderSize: SphericalComposition.previewRenderSize
/// )
/// ```
///
/// An export, or a still of what an export writes, starts from a
/// ``SphericalRenderSpec`` instead:
/// ``videoComposition(for:rendering:through:exportTimeRange:renderSize:configuring:)``.
///
/// Turn the picture by changing `view`; a paused player shows the change once its
/// frame is composed again. A preview that follows a finger draws the frames
/// itself: see ``SphericalPreviewPresenter``.
public nonisolated enum SphericalComposition {
    /// How long a lens track may go without a frame before an export fails. A
    /// short offset between the lens tracks is normal, at the end of a GoPro
    /// recording for example; within it the lens's last frame stands in.
    public static let maximumSourceFrameGap = CMTime(value: 1, timescale: 10)

    /// The size to compose a preview at: 16:9 at 1080p.
    public static var previewRenderSize: CGSize {
        let size = SphericalExportMode.previewRenderSize
        return CGSize(width: size.width, height: size.height)
    }

    /// The video tracks a stitch of `layout` reads, each once: its lens or face
    /// tracks, or the first of `videoTrackIDs` for a stitched file.
    ///
    /// - Parameters:
    ///   - layout: The layout of the file.
    ///   - videoTrackIDs: The file's video tracks, in its order.
    public static func readTrackIDs(for layout: SphericalLayout, videoTrackIDs: [CMPersistentTrackID]) -> [CMPersistentTrackID] {
        let named = layout.lensTrackIDs
        guard !named.isEmpty else { return videoTrackIDs.first.map { [$0] } ?? [] }
        var unique: [CMPersistentTrackID] = []
        for id in named where !unique.contains(id) { unique.append(id) }
        return unique
    }

    /// Which audio tracks a playable asset carries.
    ///
    /// A GoPro records the same sound twice, as stereo and as a four-channel sound
    /// field (`SA3D`), both enabled. A player would mix the sound field into the
    /// stereo as if it were loudspeaker channels.
    public enum AudioTracks: Sendable {
        /// For playing: every track with its enabled state, but no sound field
        /// beside an ordinary recording that is heard.
        case played
        /// For writing: every ordinary track; a sound field only when there is
        /// nothing else.
        case exported
        /// None, for reading pictures.
        case none
    }

    /// The ids of `tracks` (described, in moov order) that `audio` keeps.
    static func keptAudioTrackIDs(_ tracks: [SphericalAudioTrack], for audio: AudioTracks) -> [CMPersistentTrackID] {
        switch audio {
        case .played: SphericalRenderSpec.playedAudioTrackIDs(tracks)
        case .exported: SphericalRenderSpec.exportedAudioTrackIDs(tracks)
        case .none: []
        }
    }

    /// The asset to decode a 360° file through: the layout's video tracks, all
    /// enabled, and the audio tracks `audio` names, each at its own track id and
    /// its own times.
    ///
    /// It is a composition over `asset`: no bytes are copied, and `asset`'s
    /// resource loader still serves the reads.
    ///
    /// - Parameters:
    ///   - asset: The asset of the original file. Open a raw recording with
    ///     ``SphericalAssetProbe/assetOptions(pathExtension:)``.
    ///   - layout: The layout probed from the same file.
    ///   - audio: Which audio tracks to keep.
    /// - Throws: ``SphericalCompositionError`` when the tracks do not match the
    ///   layout, and what AVFoundation throws when it cannot load them.
    public static func playableAsset(from asset: AVAsset, layout: SphericalLayout, audio: AudioTracks = .played) async throws -> AVAsset {
        let videoTracks = try await asset.loadTracks(withMediaType: .video)
        let ids = readTrackIDs(for: layout, videoTrackIDs: videoTracks.map(\.trackID))
        guard !ids.isEmpty else { throw SphericalCompositionError.noVideoTrack }
        let composition = AVMutableComposition()
        for id in ids {
            guard let source = videoTracks.first(where: { $0.trackID == id }) else {
                throw SphericalCompositionError.missingTrack(id)
            }
            try await insert(source, mediaType: .video, into: composition)
        }
        let audioTracks = audio == .none ? [] : try await asset.loadTracks(withMediaType: .audio)
        var described: [SphericalAudioTrack] = []
        for track in audioTracks {
            let formats = (try? await track.load(.formatDescriptions)) ?? []
            let ambisonic = formats.contains {
                SphericalAudioTrack.isAmbisonic(extensions: CMFormatDescriptionGetExtensions($0) as? [String: Any] ?? [:])
            }
            let enabled = (try? await track.load(.isEnabled)) ?? true
            described.append(SphericalAudioTrack(trackID: track.trackID, isAmbisonic: ambisonic, isEnabled: enabled))
        }
        let kept = Set(keptAudioTrackIDs(described, for: audio))
        if kept.count < audioTracks.count {
            SphericalLog.write(.info, category: .media, "stitch leaves out \(audioTracks.count - kept.count) SA3D audio track(s)")
        }
        for source in audioTracks where kept.contains(source.trackID) {
            try await insert(source, mediaType: .audio, into: composition)
        }
        return composition
    }

    private static func insert(_ source: AVAssetTrack, mediaType: AVMediaType, into composition: AVMutableComposition) async throws {
        let range = try await source.load(.timeRange)
        let enabled = try await source.load(.isEnabled)
        guard range.duration.isValid, range.duration > .zero,
              let track = composition.addMutableTrack(withMediaType: mediaType, preferredTrackID: source.trackID)
                ?? composition.addMutableTrack(withMediaType: mediaType, preferredTrackID: kCMPersistentTrackID_Invalid)
        else { return }
        try track.insertTimeRange(range, of: source, at: range.start)
        // A disabled lens track is still read: the compositor asks for it by id.
        // Audio keeps its own state, so playback hears what it heard before.
        track.isEnabled = mediaType == .video ? true : enabled
    }

    /// The video composition that stitches `playable`.
    ///
    /// It renders the view of `liveView` at each frame's time, or the whole
    /// sphere, at the frame rate of the source.
    ///
    /// - Parameters:
    ///   - playable: The asset from ``playableAsset(from:layout:audio:)``.
    ///   - layout: The layout probed from the same file.
    ///   - liveView: The view and the stabilization, read again for every frame.
    ///   - equirectangular: Whether to render the whole sphere instead of a view.
    ///     `renderSize` should then be 2:1.
    ///   - viewportTangentScale: The part of the view's width that is rendered:
    ///     ``SphericalExportMode/viewportTangentScale`` for a reframe narrower than
    ///     16:9, which is the centre of the 16:9 view.
    ///   - atlas: Several fixed views, each rendered into its own tile from one
    ///     decode. `renderSize` is then the atlas's size, and `liveView` only
    ///     gives the stabilization.
    ///   - previewFrames: The frames of a preview that draws itself. While a
    ///     surface draws from them, the composition stitches nothing. Leave it nil
    ///     for an export or a still.
    ///   - supersamples: Whether to render larger and scale down where the source
    ///     is finer than the output, as a still or an export should. It costs too
    ///     much for playing.
    ///   - exportTimeRange: The range that is written. Within it a lens without
    ///     frames for longer than ``maximumSourceFrameGap`` fails the render; nil
    ///     draws the lens black.
    ///   - renderSize: The size of the output in pixels; made even.
    ///   - makeConfiguration: Asked once, before this returns, how to colour the
    ///     output. Without it the picture keeps the colour of the source
    ///     (``SphericalRenderConfiguration/sourceColor``).
    /// - Throws: ``SphericalCompositionError``, what `makeConfiguration` throws, and
    ///   what AVFoundation throws when it cannot load the tracks. A frame that
    ///   cannot be rendered later fails the player item or the reader with a
    ///   ``SphericalCompositorError``.
    public static func videoComposition(
        for playable: AVAsset,
        layout: SphericalLayout,
        liveView: any SphericalViewSource,
        equirectangular: Bool = false,
        viewportTangentScale: Double = 1,
        atlas: SphericalViewAtlas? = nil,
        previewFrames: SphericalPreviewFrames? = nil,
        supersamples: Bool = false,
        exportTimeRange: CMTimeRange? = nil,
        renderSize: CGSize,
        configuration makeConfiguration: SphericalRenderConfiguration.Provider? = nil
    ) async throws -> AVVideoComposition {
        let provider = makeConfiguration ?? SphericalRenderConfiguration.sourceColor
        return try await compose(
            playable, layout: layout, liveView: liveView, equirectangular: equirectangular,
            viewportTangentScale: viewportTangentScale, atlas: atlas, previewFrames: previewFrames,
            supersamples: supersamples, exportTimeRange: exportTimeRange, renderSize: renderSize,
            configuring: { (configuration: try await provider($0, $1), context: ()) }
        ).composition
    }

    /// The video composition that writes `playable` as `spec` says: its layout,
    /// its export mode and its stabilization, supersampled. For an export, and for
    /// a still that has to look like one (``SphericalRenderSpec/forScreenshot``).
    ///
    /// <doc:Rendering> shows it.
    ///
    /// The composition has a ``LiveSphericalView`` of its own, so nothing turns its
    /// picture afterwards. It reads no telemetry: do that first if
    /// ``SphericalRenderSpec/awaitsMotionData`` says so, and set
    /// ``SphericalRenderSpec/motionData``.
    ///
    /// - Parameters:
    ///   - playable: The asset from ``playableAsset(from:layout:audio:)``.
    ///   - spec: What is written.
    ///   - path: The path of the clip that is written. Nil takes the
    ///     ``SphericalRenderSpec/defaultPath`` of `spec`.
    ///   - exportTimeRange: The range that is written. Within it a lens without
    ///     frames for longer than ``maximumSourceFrameGap`` fails the render. Nil,
    ///     as for a still, draws the lens black.
    ///   - renderSize: The size of the output in pixels; made even. Nil takes the
    ///     ``SphericalRenderSpec/renderSize`` of `spec`. Another size should have
    ///     the same aspect.
    ///   - makeConfiguration: Asked once, before this returns, how to colour the
    ///     output. It gets what a ``SphericalRenderConfiguration/Provider`` gets, and
    ///     answers with the configuration and a value of your own.
    /// - Returns: The composition, and the value `makeConfiguration` answered with,
    ///   such as the grade it chose, for a caller that has to know what the frames
    ///   are.
    /// - Throws: As ``videoComposition(for:layout:liveView:equirectangular:viewportTangentScale:atlas:previewFrames:supersamples:exportTimeRange:renderSize:configuration:)``.
    public static func videoComposition<Context: Sendable>(
        for playable: AVAsset,
        rendering spec: SphericalRenderSpec,
        through path: SphericalViewPath? = nil,
        exportTimeRange: CMTimeRange?,
        renderSize: CGSize? = nil,
        configuring makeConfiguration: @Sendable (
            _ timingTrack: AVAssetTrack, _ budget: SphericalRenderBudget
        ) async throws -> (configuration: SphericalRenderConfiguration, context: Context)
    ) async throws -> (composition: AVVideoComposition, context: Context) {
        try await compose(
            playable, layout: spec.layout,
            liveView: LiveSphericalView(spec.path(forClipPath: path), motion: spec.motion),
            equirectangular: spec.writesProjection,
            viewportTangentScale: spec.exportMode.viewportTangentScale,
            supersamples: true,
            exportTimeRange: exportTimeRange,
            renderSize: renderSize ?? CGSize(width: spec.renderSize.width, height: spec.renderSize.height),
            configuring: makeConfiguration
        )
    }

    /// Both ways in end here.
    private static func compose<Context: Sendable>(
        _ playable: AVAsset,
        layout: SphericalLayout,
        liveView: any SphericalViewSource,
        equirectangular: Bool,
        viewportTangentScale: Double,
        atlas: SphericalViewAtlas? = nil,
        previewFrames: SphericalPreviewFrames? = nil,
        supersamples: Bool,
        exportTimeRange: CMTimeRange?,
        renderSize: CGSize,
        configuring makeConfiguration: @Sendable (
            AVAssetTrack, SphericalRenderBudget
        ) async throws -> (configuration: SphericalRenderConfiguration, context: Context)
    ) async throws -> (composition: AVVideoComposition, context: Context) {
        guard SphericalKernel.isAvailable else { throw SphericalCompositionError.kernelUnavailable }
        let videoTracks = try await playable.loadTracks(withMediaType: .video)
        guard let first = videoTracks.first else { throw SphericalCompositionError.noVideoTrack }
        let parameters = SphericalKernelParameters(layout: layout)
        let textureIDs = parameters.textureTrackIDs.map { $0 ?? first.trackID }
        guard let timingTrack = videoTracks.first(where: { $0.trackID == textureIDs[0] }) else {
            throw SphericalCompositionError.missingTrack(textureIDs[0])
        }
        let budget = SphericalRenderBudget(lensTextureSizes: try await lensTextureSizes(of: videoTracks, ids: textureIDs))
        let (configuration, context) = try await makeConfiguration(timingTrack, budget)
        let frameDuration = await VideoTrackTiming.frameDuration(of: timingTrack) ?? CMTime(value: 1, timescale: 30)
        let duration = try await playable.load(.duration)

        let instruction = SphericalInstruction(
            timeRange: CMTimeRange(start: .zero, duration: duration),
            textureTrackIDs: textureIDs,
            parameters: parameters,
            view: liveView,
            outputsEquirectangular: equirectangular,
            viewportTangentScale: viewportTangentScale,
            atlas: equirectangular ? nil : atlas,
            configuration: configuration,
            previewFrames: previewFrames,
            supersamples: supersamples,
            exportTimeRange: exportTimeRange
        )
        var config = AVVideoComposition.Configuration()
        config.customVideoCompositorClass = SphericalCompositor.compositorClass(for: configuration)
        config.instructions = [instruction]
        config.frameDuration = frameDuration
        config.renderSize = CGSize(width: evenPixels(renderSize.width), height: evenPixels(renderSize.height))
        config.sourceTrackIDForFrameTiming = textureIDs[0]
        if let properties = configuration.colorProperties {
            config.colorPrimaries = properties[AVVideoColorPrimariesKey]
            config.colorTransferFunction = properties[AVVideoTransferFunctionKey]
            config.colorYCbCrMatrix = properties[AVVideoYCbCrMatrixKey]
        }
        return (AVVideoComposition(configuration: config), context)
    }

    /// The pixel size of each distinct lens texture `ids` names: what one
    /// stitch holds in memory at once.
    private static func lensTextureSizes(of tracks: [AVAssetTrack], ids: [CMPersistentTrackID]) async throws -> [CGSize] {
        var sizes: [CGSize] = []
        var seen: Set<CMPersistentTrackID> = []
        for id in ids where seen.insert(id).inserted {
            guard let track = tracks.first(where: { $0.trackID == id }) else { continue }
            if let format = try await track.load(.formatDescriptions).first {
                let dimensions = CMVideoFormatDescriptionGetDimensions(format)
                sizes.append(CGSize(width: Int(dimensions.width), height: Int(dimensions.height)))
            } else {
                sizes.append(try await track.load(.naturalSize))
            }
        }
        return sizes
    }

    private static func evenPixels(_ value: CGFloat) -> CGFloat {
        let rounded = max(2, Int(value.rounded()))
        return CGFloat(rounded + rounded % 2)
    }
}
