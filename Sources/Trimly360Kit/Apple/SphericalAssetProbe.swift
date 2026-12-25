//
//  SphericalAssetProbe.swift
//  Trimly360Kit
//
//  From an `AVAsset` to the `SphericalProbeRequest` its container bytes are
//  inspected with: every video track by persistent id and coded size (DJI
//  disables its second lens track, GoPro numbers its two faces 1 and 6), and
//  the projection the format description declares. The only part of the
//  library that needs AVFoundation.
//

@_spi(Trimly360Kit) import TrimlyMediaKit
import AVFoundation
import CoreMedia
import Foundation

/// Makes a ``SphericalProbeRequest`` from an `AVAsset`.
///
/// A raw recording has to be opened with ``assetOptions(pathExtension:)``, or
/// AVFoundation does not recognise it as a movie.
public nonisolated enum SphericalAssetProbe {
    /// Containers that can carry the boxes the probe reads. No other container
    /// has them, even when AVFoundation can be made to play it.
    private static let mp4Extensions: Set<String> = ["mp4", "mov", "m4v", "qt"]

    /// Whether a file named with `pathExtension` can be 360° at all.
    static func mayBeSpherical(pathExtension: String) -> Bool {
        let ext = pathExtension.lowercased()
        return CameraFileExtensions.isRaw360(pathExtension: ext) || mp4Extensions.contains(ext)
    }

    /// The facts of `asset` a layout is decided on.
    ///
    /// Every video track is listed, enabled or not, in the asset's order. The
    /// projection and the packing are the first track's. A track without a
    /// format description has its natural size.
    ///
    /// - Parameters:
    ///   - asset: The asset of the original file, not of a composition.
    ///   - pathExtension: The extension of the file without a dot, any case.
    /// - Returns: The request, or nil when no container with this extension can
    ///   hold a 360° video, or the asset has no video track.
    /// - Throws: What AVFoundation throws when it cannot load the tracks.
    public static func request(for asset: AVAsset, pathExtension: String) async throws -> SphericalProbeRequest? {
        guard mayBeSpherical(pathExtension: pathExtension) else { return nil }
        let tracks = try await asset.loadTracks(withMediaType: .video)
        guard !tracks.isEmpty else { return nil }
        var facts: [SphericalProbe.VideoTrack] = []
        var projection: DeclaredProjection?
        var packing: DeclaredViewPacking?
        for track in tracks {
            // Every video track, enabled or not: DJI disables its second lens.
            let formats = try await track.load(.formatDescriptions)
            if let format = formats.first {
                let size = CMVideoFormatDescriptionGetDimensions(format)
                facts.append(.init(id: track.trackID, width: Int(size.width), height: Int(size.height)))
                if facts.count == 1 {
                    projection = declaredProjection(of: format)
                    packing = declaredViewPacking(of: format)
                }
            } else {
                let size = try await track.load(.naturalSize)
                facts.append(.init(id: track.trackID, width: Int(size.width), height: Int(size.height)))
            }
        }
        return SphericalProbeRequest(
            pathExtension: pathExtension, videoTracks: facts,
            declaredProjection: projection, declaredViewPacking: packing
        )
    }

    /// The same request, made from the asset's file opened once more with
    /// `AVURLAssetShouldParseExternalSphericalTagsKey`, so that a stitched file
    /// tagged only with Spherical Video V2 declares its projection.
    ///
    /// For a caller who cannot read the container's bytes: AVFoundation then
    /// parses the boxes ``SphericalProbeRequest/inspect(reading:cameras:)``
    /// would read, and ``SphericalProbeRequest/declaredLayout`` has the answer.
    ///
    /// - Returns: The request; nil where ``request(for:pathExtension:)`` gives
    ///   nil, for an asset that is not a local file, and on tvOS, whose SDK has
    ///   no such option.
    /// - Throws: What AVFoundation throws when it cannot load the tracks.
    public static func requestParsingExternalTags(for asset: AVAsset, pathExtension: String) async throws -> SphericalProbeRequest? {
        #if os(tvOS)
        return nil
        #else
        guard let url = (asset as? AVURLAsset)?.url, url.isFileURL else { return nil }
        var options = assetOptions(pathExtension: pathExtension)
        options[AVURLAssetShouldParseExternalSphericalTagsKey] = true
        return try await request(for: AVURLAsset(url: url, options: options), pathExtension: pathExtension)
        #endif
    }

    /// `kCMFormatDescriptionExtension_ViewPackingKind` of a video format: how
    /// a frame-packed stereo picture holds its eyes. Nil when
    /// the format declares none: mono, or MV-HEVC stereo in separate layers.
    static func declaredViewPacking(of format: CMFormatDescription) -> DeclaredViewPacking? {
        guard let declared = CMFormatDescriptionGetExtension(
            format, extensionKey: kCMFormatDescriptionExtension_ViewPackingKind
        ) as? String else { return nil }
        let sideBySide = kCMFormatDescriptionViewPackingKind_SideBySide as String
        let overUnder = kCMFormatDescriptionViewPackingKind_OverUnder as String
        return switch declared {
        case sideBySide: .sideBySide
        case overUnder: .overUnder
        default: .other
        }
    }

    /// `kCMFormatDescriptionExtension_ProjectionKind` of a video format: what
    /// AVFoundation read natively, or synthesised from Spherical Video V2 when
    /// the asset was opened with the parse option.
    static func declaredProjection(of format: CMFormatDescription) -> DeclaredProjection? {
        guard let declared = CMFormatDescriptionGetExtension(
            format, extensionKey: kCMFormatDescriptionExtension_ProjectionKind
        ) as? String else { return nil }
        let rectilinear = kCMFormatDescriptionProjectionKind_Rectilinear as String
        let equirectangular = kCMFormatDescriptionProjectionKind_Equirectangular as String
        let halfEquirectangular = kCMFormatDescriptionProjectionKind_HalfEquirectangular as String
        return switch declared {
        case rectilinear: .rectilinear
        case equirectangular: .equirectangular
        case halfEquirectangular: .halfEquirectangular
        default: .other
        }
    }

    /// The `AVURLAsset` options a file with this extension needs to open as a
    /// movie: a raw recording's extension names no type AVFoundation knows,
    /// though every one is an MP4. Empty for any other file.
    public static func assetOptions(pathExtension: String) -> [String: any Sendable] {
        CameraFileExtensions.isRaw360(pathExtension: pathExtension)
            ? [AVURLAssetOverrideMIMETypeKey: "video/mp4"]
            : [:]
    }
}
