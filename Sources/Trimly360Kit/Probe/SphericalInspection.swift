//
//  SphericalInspection.swift
//  Trimly360Kit
//
//  What probing one file found: the facts it was asked about, the spherical
//  metadata it read on the way, and an outcome that says why when there is no
//  layout. A cube map, a stereo sphere and a video with no projection at all
//  all come without a layout, and a caller has to be able to tell them apart.
//
//  Only this module builds one, so its parts always belong together: `layout`
//  and `rawFormatHint` are derived, and a missing request means that nothing
//  was probed.
//

@_spi(Trimly360Kit) import TrimlyMediaKit
import Foundation

/// What probing one file found. An immutable value that keeps no file open.
public nonisolated struct SphericalInspection: Sendable {
    /// The tracks and the declarations the verdict was made on; nil only when
    /// a file was skipped before they were read.
    public let request: SphericalProbeRequest?
    /// The Spherical Video metadata of the container, when this inspection
    /// read it and it said something. A raw recording or a projection the
    /// format description declares decides without it, so nil does not mean
    /// that the file has no tags.
    public let metadata: SphericalVideoMetadata?
    /// The verdict, with the reason when there is no layout.
    public let outcome: SphericalProbeOutcome

    init(request: SphericalProbeRequest, metadata: SphericalVideoMetadata? = nil, outcome: SphericalProbeOutcome) {
        self.request = request
        self.metadata = metadata
        self.outcome = outcome
    }

    /// A file that was not probed, before there was a request.
    init(skipped reason: SphericalSkipReason) {
        request = nil
        metadata = nil
        outcome = .notProbed(reason)
    }

    /// The layout to stitch or show the file with; nil unless ``outcome`` is
    /// ``SphericalProbeOutcome/supported(_:)``.
    public var layout: SphericalLayout? {
        if case let .supported(layout) = outcome { return layout }
        return nil
    }

    /// The raw format the file extension chose. It says which rules were
    /// applied, not which camera recorded the file. Nil for any other file.
    public var rawFormatHint: RawSphericalFormat? {
        request.flatMap { CameraFileExtensions.rawFormat(pathExtension: $0.pathExtension) }
    }
}

/// The verdict on a file.
public nonisolated enum SphericalProbeOutcome: Hashable, Sendable {
    /// One of the known layouts. Nothing was decoded, and the calibration may
    /// be the camera's nominal one (``LensCalibration/source``).
    case supported(SphericalLayout)
    /// Something specific is in the way.
    case unsupported(SphericalUnsupportedReason)
    /// The bounded reads found no projection that can be used: a flat video,
    /// one that only says it is stereo, or damaged boxes the reader cannot
    /// tell from missing ones.
    case noEvidence
    /// The file was not looked at.
    case notProbed(SphericalSkipReason)
}

/// Why a file that is, or claims to be, a 360° video has no layout.
public nonisolated enum SphericalUnsupportedReason: Hashable, Sendable {
    /// The extension names a raw recording, but its video tracks fit none of
    /// that camera's layouts.
    case rawTrackLayout
    /// A sphere with both eyes packed into the frame.
    case stereoPacking
    /// A cube map (`cbmp`).
    case cubemap
    /// A mesh projection (`mshp`), which VR180 cameras write.
    case mesh
    /// An equirectangular crop that leaves no picture.
    case invalidBounds
}

/// Why a file was not looked at.
public nonisolated enum SphericalSkipReason: Hashable, Sendable {
    /// No container that can hold a 360° video has this extension.
    case unsupportedExtension
    /// The file has no video track.
    case noVideoTrack
}
