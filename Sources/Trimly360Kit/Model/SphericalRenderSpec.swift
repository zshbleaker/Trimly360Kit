//
//  SphericalRenderSpec.swift
//  Trimly360Kit
//
//  What an export of a 360° file renders: the layout the file was probed with,
//  the file's view path, its export mode and its levelling. One spec per file; a
//  clip with a path of its own exports through that (`path(forClipPath:)`).
//
//  Also the one rule for which audio a render carries: the ordinary recording,
//  not an SA3D (ambisonic) alternate. GoPro MAX marks both its AAC and its
//  four-channel `in32` enabled; AVFoundation's encode paths do not keep the SA3D
//  sample-entry box, so the alternate would come out as four unlabelled channels,
//  and its sound field turns with the camera, not with the reframed picture.
//

import CoreMedia
import Foundation

/// One audio track of a recording, as the rule sees it that chooses between an
/// ordinary recording and an ambisonic one of the same sound.
public nonisolated struct SphericalAudioTrack: Hashable, Sendable {
    let trackID: CMPersistentTrackID
    /// The track's sample entry carries `SA3D` (`isAmbisonic(extensions:)`).
    let isAmbisonic: Bool
    /// The file marks it enabled: what a player renders.
    var isEnabled: Bool = true

    init(trackID: CMPersistentTrackID, isAmbisonic: Bool, isEnabled: Bool = true) {
        self.trackID = trackID
        self.isAmbisonic = isAmbisonic
        self.isEnabled = isEnabled
    }

    /// Whether an audio track is ambisonic (Spherical Audio, `SA3D`): its
    /// channels are a sound field, not loudspeakers, and must not be mixed as if
    /// they were. The number of channels does not tell: ordinary PCM can have
    /// four as well.
    ///
    /// - Parameter extensions: The extensions of the track's format description
    ///   (`CMFormatDescriptionGetExtensions`).
    public static func isAmbisonic(extensions: [String: Any]) -> Bool {
        let atoms = extensions[kCMFormatDescriptionExtension_SampleDescriptionExtensionAtoms as String] as? [String: Any]
        return atoms?["SA3D"] != nil
    }
}

/// What an export of a 360° file renders. Equal specs render equal pictures.
///
/// ``SphericalComposition/videoComposition(for:rendering:through:exportTimeRange:renderSize:configuring:)``
/// makes the composition for it.
public nonisolated struct SphericalRenderSpec: Hashable, Sendable {
    /// The layout of the file.
    public internal(set) var layout: SphericalLayout
    /// The path of the file, for a clip without one of its own.
    public internal(set) var defaultPath: SphericalViewPath
    /// What the file is written as.
    public var exportMode: SphericalExportMode
    /// The width of the file's whole sphere in pixels; 0 while unknown. A still
    /// of a file that is exported as a whole sphere takes its resolution from it
    /// (`forScreenshot`).
    let sphereWidth: Int
    /// Whether the picture is stabilized and kept level.
    public internal(set) var stabilization: SphericalStabilization
    /// The file's telemetry, when it has been read. A render that needs it reads
    /// it first (``awaitsMotionData``); without it the picture has the layout's
    /// own levelling. Two reads of one file make equal specs.
    public var motionData: SphericalMotionData?

    /// A spec.
    ///
    /// - Parameters:
    ///   - layout: The layout of the file.
    ///   - defaultPath: The path of the file, for a clip without one of its own.
    ///   - exportMode: What the file is written as.
    ///   - sphereWidth: The width of the file's whole sphere in pixels
    ///     (``SphericalExportMode/defaultEquirectangularSize(for:videoTrackSize:)``);
    ///     0 when unknown.
    ///   - stabilization: Whether the picture is stabilized and kept level.
    ///   - motionData: The file's telemetry, if it has been read.
    public init(
        layout: SphericalLayout, defaultPath: SphericalViewPath, exportMode: SphericalExportMode,
        sphereWidth: Int = 0,
        stabilization: SphericalStabilization = .default, motionData: SphericalMotionData? = nil
    ) {
        self.layout = layout
        self.defaultPath = defaultPath
        self.exportMode = exportMode
        self.sphereWidth = max(0, sphereWidth)
        self.stabilization = stabilization
        self.motionData = motionData
    }

    /// A spec whose file shows one view everywhere.
    init(
        layout: SphericalLayout,
        defaultView: SphericalView,
        exportMode: SphericalExportMode,
        sphereWidth: Int = 0
    ) {
        self.init(
            layout: layout,
            defaultPath: SphericalViewPath(defaultView),
            exportMode: exportMode,
            sphereWidth: sphereWidth
        )
    }

    /// What every frame turns by besides its view
    /// (``SphericalMotionCorrection/resolve(_:layout:data:)``); nil for the
    /// layout's own levelling.
    public var motion: SphericalMotionCorrection? {
        SphericalMotionCorrection.resolve(stabilization, layout: layout, data: motionData)
    }

    /// Whether the fallback leaves an enabled motion correction unapplied.
    /// GoPro gravity can lock the horizon without satisfying stabilization.
    var lacksRequestedMotionCorrection: Bool {
        let mode = motion?.mode
        if case .tracked = mode { return false }
        return stabilization.stabilize || (stabilization.resolvedHorizonLock(for: layout) && mode != .gravity)
    }

    /// Whether the stabilization or levelling asked for is missing from any part
    /// of `ranges`: altogether, because the file has no attitude, or from some
    /// moment on, because the telemetry was cut short before a range ends. The
    /// frames without it have the layout's own levelling.
    ///
    /// Ask it once ``awaitsMotionData`` is false.
    ///
    /// - Parameter ranges: What is rendered, in seconds on the clock of the
    ///   source video.
    public func lacksMotionCorrection(over ranges: [ClosedRange<Double>]) -> Bool {
        if lacksRequestedMotionCorrection { return true }
        let coverageEnd: Double? = switch motion?.mode {
        case .tracked: motionData?.attitudeEndsAt
        case .gravity: motionData?.gravity?.coverageEnd
        case .fixed, nil: nil
        }
        guard let end = coverageEnd else { return false }
        return ranges.contains { $0.upperBound > end }
    }

    /// Whether the telemetry still has to be read before rendering: these settings
    /// need it, the layout may have it, and ``motionData`` is nil.
    public var awaitsMotionData: Bool {
        motionData == nil && stabilization.needsMotionData(for: layout) && SphericalMotionReader.mayHaveMotion(layout)
    }

    /// What a cached still of the file depends on: its layout, not the view or
    /// the export mode.
    public var frameSpec: SphericalFrameSpec {
        SphericalFrameSpec(layout: layout)
    }

    /// The path a clip exports through: its own, or the file's. Never the path of
    /// another clip that covers the same time, as a ``SphericalViewTimeline``
    /// would answer: an export writes one clip.
    public func path(forClipPath clipPath: SphericalViewPath?) -> SphericalViewPath {
        clipPath ?? defaultPath
    }

    /// What the composition renders for `view` at the export's aspect
    /// (`SphericalExportMode.viewportTangentScale`).
    func exportProjection(_ view: SphericalView) -> SphericalOutputProjection {
        .viewport(view.normalized, halfWidthScale: exportMode.viewportTangentScale)
    }

    /// The size the export renders at.
    public var renderSize: RenderSize { exportMode.exportRenderSize }

    /// Whether the export is the whole sphere and has to be tagged as 360° video,
    /// by the encoder's projection property or ``SphericalVideoMetadataWriter``.
    public var writesProjection: Bool { exportMode.isEquirectangular }

    /// What a still of this file renders. A reframe keeps its frame; a file that
    /// is exported as a whole sphere is shown through its view as a 16:9 reframe,
    /// at the resolution of its sphere when that is known.
    public var forScreenshot: SphericalRenderSpec {
        guard writesProjection else { return self }
        var spec = self
        spec.exportMode = sphereWidth > 0
            ? SphericalExportMode.default.resolvingResolution(sphereWidth: sphereWidth)
            : .default
        return spec
    }

    /// The audio tracks a reframed export keeps, in track order: every
    /// ordinary track, and an SA3D alternate only when nothing else is there
    /// (better four unlabelled channels than silence).
    static func exportedAudioTrackIDs(_ tracks: [SphericalAudioTrack]) -> [CMPersistentTrackID] {
        let ordinary = tracks.filter { !$0.isAmbisonic }
        return (ordinary.isEmpty ? tracks : ordinary).map(\.trackID)
    }

    /// The audio tracks a player carries, in track order, each keeping its
    /// enabled state. A GoPro MAX enables both its stereo AAC and its
    /// four-channel SA3D alternate; `AVPlayer` would mix the alternate's raw
    /// W/Y/Z/X coefficients into the stereo as plain channels — nothing here
    /// decodes ambisonics. So the alternate goes whenever an enabled ordinary
    /// track is heard. With no ordinary track enabled the alternate is what
    /// plays, and it stays.
    static func playedAudioTrackIDs(_ tracks: [SphericalAudioTrack]) -> [CMPersistentTrackID] {
        let heardOrdinary = tracks.contains { $0.isEnabled && !$0.isAmbisonic }
        return tracks.filter { !(heardOrdinary && $0.isAmbisonic) }.map(\.trackID)
    }
}
