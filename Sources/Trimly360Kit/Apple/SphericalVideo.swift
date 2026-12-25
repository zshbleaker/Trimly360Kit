//
//  SphericalVideo.swift
//  Trimly360Kit
//
//  The entry for a caller who has the URL of a local file: it puts the asset
//  probe, the byte source and the readers together and runs the blocking parts
//  where they may block. It decides nothing itself. What a file is, is up to
//  `SphericalProbeRequest`, as for a caller who does these steps by hand.
//

@_spi(Trimly360Kit) import TrimlyMediaKit
import AVFoundation
import Foundation

/// A local video file: whether it is a 360° video, and its telemetry on request.
///
/// ```swift
/// let video = try await SphericalVideo.open(url)
/// switch video.inspection.outcome {
/// case .supported(let layout): print(layout.cameraName ?? "360° video")
/// case .unsupported(let reason): print("a 360° video that cannot be shown:", reason)
/// case .noEvidence, .notProbed: print("not a 360° video")
/// }
/// if let motion = try await video.loadMotion() {
///     print(motion.hasAttitude)
/// }
/// ```
///
/// ## The file
///
/// The file must not be changed while it is in use. A raw recording that can
/// have telemetry stays open for ``loadMotion()``, until the last copy of this
/// value is gone and no read is running. Any other file is closed when
/// ``open(_:keepingAsset:)`` returns. Someone who needs only the facts keeps
/// ``inspection``, which holds no file.
///
/// If you ask for the ``asset``, a file with a layout stays open for it too, as
/// long as this value or the asset is in use.
///
/// Security-scoped access is the caller's: start it before
/// ``open(_:keepingAsset:)`` and keep it until the last ``loadMotion()`` has
/// returned, and while the ``asset`` is in use.
///
/// ## Threads and cancellation
///
/// Both calls may be made from any actor, the main actor included. Blocking
/// reads run on a small queue of the library's own, so with many files at once
/// some wait for their turn. A cancelled task gets a `CancellationError` and
/// never a result; a read that has begun ends first.
///
/// ## Other sources
///
/// For an asset that is already open, a file on a server or a file in memory,
/// use ``SphericalAssetProbe`` or a ``SphericalProbeRequest`` made by hand, with
/// a ``MediaByteSource``.
public nonisolated struct SphericalVideo: Sendable {
    /// What probing the file found. A value of its own: keeping it does not keep
    /// the file open.
    public let inspection: SphericalInspection

    /// The asset the file was probed through, for playing it, for stills and for an
    /// export, so that the file does not have to be opened again.
    ///
    /// Nil unless ``open(_:keepingAsset:)`` was told to keep it. Then there is one
    /// exactly when ``inspection`` has a layout. It is made with
    /// ``SphericalAssetProbe/assetOptions(pathExtension:)``, which a raw recording
    /// needs, and has its tracks loaded. Every copy of this value has the same asset.
    public let asset: AVURLAsset?

    /// The open file, kept only for a layout that can have telemetry.
    private let source: (any MediaByteSource)?

    /// Opens a file and finds out whether it is a 360° video and how its picture
    /// is laid out.
    ///
    /// A bounded part of the file is read, and nothing is decoded. A file that is
    /// no 360° video is an answer, not an error: see
    /// ``SphericalInspection/outcome``.
    ///
    /// The file's extension, in any case, chooses what is looked for:
    ///
    /// - `insv`, `osv` and `360` are read as raw recordings of that camera. A
    ///   file that is something else is
    ///   ``SphericalUnsupportedReason/rawTrackLayout``, or gets a wrong layout if
    ///   its tracks happen to have the shape of that camera's: a finished 2:1
    ///   video named `insv` is taken for two lenses side by side.
    /// - `mp4`, `mov`, `m4v` and `qt` are read as finished videos, by their
    ///   spherical metadata. A raw recording renamed to one of them is not
    ///   recognised.
    /// - With any other extension, or none, the file is not opened, whatever is
    ///   in it and even if it does not exist:
    ///   ``SphericalSkipReason/unsupportedExtension``. If you know what such a
    ///   file is, open the asset yourself and give the right extension to
    ///   ``SphericalAssetProbe/request(for:pathExtension:)``.
    ///
    /// An Insta360 file whose own lens parameters are gone gets the nominal ones
    /// (``LensCalibration/source``). To use those of another file of the same
    /// camera, call ``SphericalProbeRequest/inspect(reading:cameras:)`` with a
    /// store.
    ///
    /// - Parameters:
    ///   - url: A file URL.
    ///   - keepingAsset: Whether to keep the ``asset``, for a caller who goes on to
    ///     draw the video. A file with a layout then stays open as long as the value
    ///     or the asset is in use.
    /// - Throws: ``MediaInputError/nonFileURL`` for any other URL;
    ///   `CancellationError`; the error of AVFoundation or of the system
    ///   (`POSIXError`) for a file that is missing, cannot be read or is no
    ///   movie.
    public static func open(_ url: URL, keepingAsset: Bool = false) async throws -> SphericalVideo {
        try await open(url, keepingAsset: keepingAsset) { try LocalMediaByteSource(url: $0) }
    }

    /// `makeSource` opens the file's bytes. It is called at most once, on the
    /// queue for blocking reads, and only when the bytes are needed.
    static func open(
        _ url: URL, keepingAsset: Bool = false, makeSource: @escaping @Sendable (URL) throws -> any MediaByteSource
    ) async throws -> SphericalVideo {
        guard url.isFileURL else { throw MediaInputError.nonFileURL }
        try Task.checkCancellation()
        let pathExtension = url.pathExtension
        guard SphericalAssetProbe.mayBeSpherical(pathExtension: pathExtension) else {
            return SphericalVideo(inspection: SphericalInspection(skipped: .unsupportedExtension), asset: nil, source: nil)
        }
        guard let (request, asset) = try await request(for: url, pathExtension: pathExtension, keepingAsset: keepingAsset) else {
            // The extension passed, so only the tracks can be missing.
            return SphericalVideo(inspection: SphericalInspection(skipped: .noVideoTrack), asset: nil, source: nil)
        }
        if let inspection = try request.inspectWithoutReading() {
            return SphericalVideo(inspection: inspection, asset: inspection.layout.flatMap { _ in asset }, source: nil)
        }
        return try await BlockingReads.shared.run {
            let source = try makeSource(url)
            let inspection = try request.inspect(reading: source)
            let mayHaveMotion = inspection.layout.map(SphericalMotionReader.mayHaveMotion) ?? false
            return SphericalVideo(
                inspection: inspection, asset: inspection.layout.flatMap { _ in asset }, source: mayHaveMotion ? source : nil
            )
        }
    }

    /// The request of the asset probe. AVFoundation has errors of its own for a
    /// cancelled load, or finishes it; a caller sees only `CancellationError`.
    /// Unless the asset is kept it ends here, and with it its hold on the file.
    private static func request(
        for url: URL, pathExtension: String, keepingAsset: Bool
    ) async throws -> (request: SphericalProbeRequest, asset: AVURLAsset?)? {
        let asset = AVURLAsset(url: url, options: SphericalAssetProbe.assetOptions(pathExtension: pathExtension))
        do {
            let request = try await SphericalAssetProbe.request(for: asset, pathExtension: pathExtension)
            try Task.checkCancellation()
            return request.map { ($0, keepingAsset ? asset : nil) }
        } catch {
            try Task.checkCancellation()
            throw error
        }
    }

    /// The telemetry of the recording: how the camera turned, and where gravity
    /// was.
    ///
    /// Reads tens of megabytes of a long recording. Every call reads again, so
    /// keep the result, and do not call this for each frame. What it returns and
    /// how a long recording is cut off is described at
    /// ``SphericalMotionReader/read(_:layout:)``.
    ///
    /// - Returns: The telemetry, or nil when the recording has none that is
    ///   usable. For a stitched video and for a file without a layout it is nil
    ///   without reading anything.
    /// - Throws: `CancellationError`, ``MP4ReadError`` for telemetry
    ///   that is there but cannot be read, and `POSIXError` when reading the file
    ///   fails.
    public func loadMotion() async throws -> SphericalMotionData? {
        guard let source, let layout = inspection.layout else { return nil }
        return try await BlockingReads.shared.run { try SphericalMotionReader.read(source, layout: layout) }
    }
}
