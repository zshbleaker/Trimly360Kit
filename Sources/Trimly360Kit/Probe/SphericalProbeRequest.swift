//
//  SphericalProbeRequest.swift
//  Trimly360Kit
//
//  The facts a verdict is made on, and `inspect`, the one way from them and a
//  file's bytes to that verdict. `SphericalAssetProbe` builds a request from an
//  `AVAsset`; a caller with a demuxer of its own builds one by hand. Nothing
//  here imports AVFoundation.
//
//  What each branch reads, and in which order:
//  - `.insv`: the trailer, once.
//  - `.osv`: the camd box, then the first djmd sample if the tracks fit.
//  - `.360`: the first gpmd packet, if the tracks fit.
//  - Anything else: nothing when the format description declares a sphere,
//    else the spherical boxes of the first video track.
//

@_spi(Trimly360Kit) import TrimlyMediaKit
import Foundation

/// What is known about a file before its container bytes are read, and the
/// question whether it is a 360° video.
///
/// ``SphericalAssetProbe/request(for:pathExtension:)`` makes one from an
/// `AVAsset`. A caller with a demuxer of its own makes one by hand:
///
/// ```swift
/// let request = SphericalProbeRequest(
///     pathExtension: "insv",
///     videoTracks: [.init(id: 1, width: 3840, height: 3840), .init(id: 2, width: 3840, height: 3840)]
/// )
/// let inspection = try request.inspect(reading: source)
/// ```
///
/// Two equal requests over the same bytes get the same verdict, so a request
/// can be stored beside a cached one and compared.
public nonisolated struct SphericalProbeRequest: Codable, Hashable, Sendable {
    /// The file extension in lower case, without a dot. It chooses whose rules
    /// apply: `insv`, `osv` and `360` are raw recordings, anything else, an
    /// empty string included, is read as a video that is already stitched.
    public internal(set) var pathExtension: String
    /// Every video track in the order of the container, disabled ones
    /// included: DJI disables its second lens track.
    public internal(set) var videoTracks: [SphericalProbe.VideoTrack]
    /// The projection the first video track's format description declares; nil
    /// when it declares none.
    public internal(set) var declaredProjection: DeclaredProjection?
    /// How the first video track's format description says a stereo picture is
    /// packed in the frame; nil for mono. A request encoded without this field
    /// decodes with none.
    public internal(set) var declaredViewPacking: DeclaredViewPacking?

    /// A request made by hand.
    ///
    /// The tracks must be those of the file the bytes come from, not of a
    /// transcoded copy. They are checked by ``inspect(reading:cameras:)``.
    ///
    /// - Parameters:
    ///   - pathExtension: The file extension without a dot, any case. Leave it
    ///     empty for a stitched video without a file name.
    ///   - videoTracks: Every video track in the order of the container,
    ///     disabled ones included.
    ///   - declaredProjection: What the format description of the first video
    ///     track declares, if that is known.
    ///   - declaredViewPacking: How that format description says a stereo
    ///     picture is packed; nil for mono.
    public init(
        pathExtension: String = "",
        videoTracks: [SphericalProbe.VideoTrack],
        declaredProjection: DeclaredProjection? = nil,
        declaredViewPacking: DeclaredViewPacking? = nil
    ) {
        self.pathExtension = pathExtension.lowercased()
        self.videoTracks = videoTracks
        self.declaredProjection = declaredProjection
        self.declaredViewPacking = declaredViewPacking
    }

    /// The layout the declaration in the format description alone decides,
    /// before any byte of the container is read. Nil for a flat or undeclared
    /// video and for a frame-packed stereo one.
    ///
    /// ``inspect(reading:cameras:)`` agrees with it for a stitched video. For a
    /// raw recording the bytes decide, whatever this says.
    public var declaredLayout: SphericalLayout? {
        if case let .layout(layout) = SphericalProbe.declaredStitch(projection: declaredProjection, viewPacking: declaredViewPacking) {
            return layout
        }
        return nil
    }

    /// What the bytes of the file say about this request.
    ///
    /// Reads synchronously on the calling thread, a bounded part of the file:
    /// call it where blocking is allowed, not on the main thread or a thread of
    /// Swift's cooperative pool. Only the static layout is read. The attitude
    /// and gravity over the recording are telemetry
    /// (``SphericalMotionReader``).
    ///
    /// - Parameters:
    ///   - source: The whole container the tracks belong to. It is used until
    ///     the call returns, not kept.
    ///   - cameras: Keeps an Insta360's lens parameters by serial number, for a
    ///     file whose own calibration string is gone. Without a store such a
    ///     file gets the nominal lens.
    /// - Returns: The verdict. A request without tracks is
    ///   ``SphericalProbeOutcome/notProbed(_:)``.
    /// - Throws: ``MediaInputError/invalidTracks`` before any read, and the
    ///   errors of `source` as they are: a failed read is never a verdict.
    public func inspect(
        reading source: any MediaByteSource,
        cameras: (any SphericalCameraCalibrationStore)? = nil
    ) throws -> SphericalInspection {
        if let decided = try inspectWithoutReading() { return decided }
        switch CameraFileExtensions.rawFormat(pathExtension: pathExtension) {
        case .insta360:
            let trailer = try Insta360TrailerReader.read(source)
            return raw(SphericalProbe.insta360Layout(trailer: trailer, videoTracks: videoTracks, cameras: cameras))
        case .dji:
            let calibration = try DJICamdBox.read(source)
            guard SphericalProbe.djiLayout(calibration: calibration, videoTracks: videoTracks) != nil else { return raw(nil) }
            // The first djmd frame's attitude only: the layout's static
            // levelling, as a GoPro's first GRAV is.
            return raw(SphericalProbe.djiLayout(
                calibration: calibration, videoTracks: videoTracks, startDown: try DJIMotionReader.startDown(source)
            ))
        case .goPro:
            guard SphericalProbe.goProLayout(videoTracks: videoTracks) != nil else { return raw(nil) }
            // The first gpmd packet only, for the same reason.
            return raw(SphericalProbe.goProLayout(videoTracks: videoTracks, startDown: try GoProGravityReader.startDown(source)))
        case nil:
            let metadata = try SphericalVideoMetadataReader.read(source)
            return SphericalInspection(request: self, metadata: metadata, outcome: SphericalProbe.stitchedOutcome(metadata: metadata))
        }
    }

    /// The part of ``inspect(reading:cameras:)`` that comes before the first
    /// read: the verdict when the request alone decides it, nil when the bytes
    /// do. For a caller who would have to open the file first.
    func inspectWithoutReading() throws -> SphericalInspection? {
        guard !videoTracks.isEmpty else { return SphericalInspection(request: self, outcome: .notProbed(.noVideoTrack)) }
        guard hasValidTracks else { throw MediaInputError.invalidTracks }
        guard CameraFileExtensions.rawFormat(pathExtension: pathExtension) == nil else { return nil }
        return switch SphericalProbe.declaredStitch(projection: declaredProjection, viewPacking: declaredViewPacking) {
        case let .layout(layout): SphericalInspection(request: self, outcome: .supported(layout))
        case .unsupportedStereo: SphericalInspection(request: self, outcome: .unsupported(.stereoPacking))
        case .undeclared: nil
        }
    }

    /// The verdict on a raw recording: the only thing that rules a layout out
    /// is the shape of its tracks.
    private func raw(_ layout: SphericalLayout?) -> SphericalInspection {
        SphericalInspection(request: self, outcome: layout.map { .supported($0) } ?? .unsupported(.rawTrackLayout))
    }

    /// Whether the tracks could come from a file at all. A size of zero could
    /// (a track whose format is not known); it fits no layout.
    private var hasValidTracks: Bool {
        Set(videoTracks.map(\.id)).count == videoTracks.count
            && videoTracks.allSatisfy { $0.id > 0 && $0.width >= 0 && $0.height >= 0 }
    }
}
