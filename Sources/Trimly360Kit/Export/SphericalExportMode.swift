//
//  SphericalExportMode.swift
//  Trimly360Kit
//
//  What a spherical file is written as: a flat video reframed through a view (the
//  default, 16:9), or the whole sphere as a 2:1 equirectangular picture with
//  projection metadata. The sizes both can have. The shape and resolution of a
//  reframe are in `ReframedFrame.swift`; `SphericalRenderSpec` is what a render
//  reads.
//

import Foundation

/// A 2:1 equirectangular output, even on both sides.
public nonisolated struct EquirectangularSize: Codable, Hashable, Sendable {
    /// The width in pixels: 360° of longitude.
    public let width: Int
    /// The height in pixels: half the width, 180° of latitude.
    public var height: Int { width / 2 }

    /// `width` made even and at least 2; the height follows.
    public init(width: Int) {
        self.width = max(2, width - width % 2)
    }
}

/// A render size in pixels.
public nonisolated struct RenderSize: Hashable, Sendable {
    /// The width.
    public let width: Int
    /// The height.
    public let height: Int

    /// A size.
    public init(width: Int, height: Int) {
        self.width = width
        self.height = height
    }
}

/// What a 360° video is written as. The encoded form is stable.
public nonisolated enum SphericalExportMode: Codable, Hashable, Sendable {
    /// A flat video through a view. A nil `resolution` leaves it to the source:
    /// ``resolvingResolution(sphereWidth:among:)`` fills it in.
    case reframed(aspect: ReframedAspect, resolution: ReframedResolution? = nil)
    /// The whole sphere, as a 2:1 equirectangular picture.
    case equirectangular(size: EquirectangularSize)

    /// A 16:9 reframe at the resolution of its source.
    public static let `default` = SphericalExportMode.reframed(aspect: .landscape16x9)

    /// The size to compose a preview at: the default reframe with a long edge of
    /// 1920 pixels.
    public static let previewRenderSize = SphericalExportMode.default.renderSize(longEdgeLimit: 1920)

    /// The standard equirectangular widths a picker offers, largest first.
    public static let standardEquirectangularWidths = [7680, 5760, 3840]

    /// The size this mode renders at with a given long edge, both sides even: a
    /// reframe puts `longEdgeLimit` on its long edge, whatever resolution it has
    /// chosen; an equirectangular export is its own size, whatever the limit.
    public func renderSize(longEdgeLimit: Int) -> RenderSize {
        switch self {
        case let .reframed(aspect, _):
            let long = max(2, longEdgeLimit - longEdgeLimit % 2)
            let shortRaw = aspect.ratio >= 1 ? Double(long) / aspect.ratio : Double(long) * aspect.ratio
            var short = Int(shortRaw.rounded())
            short = max(2, short + short % 2)
            return aspect.ratio >= 1 ? RenderSize(width: long, height: short) : RenderSize(width: short, height: long)
        case let .equirectangular(size):
            return RenderSize(width: size.width, height: size.height)
        }
    }

    /// The size of the sphere a file holds: the equirectangular size that keeps
    /// its detail, and a better answer to "what resolution is it" than the size
    /// of one of its tracks.
    ///
    /// Twice the side of a lens for a fisheye pair (X4, X5, Osmo 360:
    /// 7680 × 3840), four faces wide for a GoPro (MAX: 5376 × 2688, GoPro's own
    /// "5.6K"), the width of the picture for a stitched file.
    ///
    /// - Parameters:
    ///   - layout: The layout of the file.
    ///   - videoTrackSize: The coded size of its first video track. A width
    ///     that comes out below 2 counts as unknown and gives 3840.
    public static func defaultEquirectangularSize(for layout: SphericalLayout, videoTrackSize: RenderSize) -> EquirectangularSize {
        let width: Int
        switch layout {
        case .dualFisheye: width = videoTrackSize.height * 2
        case let .goProEAC(geometry, _): width = geometry.face * 4
        case .equirectangular: width = videoTrackSize.width
        }
        return EquirectangularSize(width: width >= 2 ? width : 3840)
    }

    /// The long edge a reframe without a resolution is composed at: that of a
    /// file whose source size is unknown.
    static let reframedLongEdge = 3840

    /// The size an export of this mode renders at. A reframe without a
    /// resolution counts as 4K; resolve it first
    /// (``resolvingResolution(sphereWidth:among:)``) if the source is known.
    public var exportRenderSize: RenderSize {
        switch self {
        case let .reframed(_, resolution): renderSize(longEdgeLimit: resolution?.longEdge ?? Self.reframedLongEdge)
        case .equirectangular: renderSize(longEdgeLimit: Self.reframedLongEdge)
        }
    }

    /// The shape of a reframe; nil for the whole sphere.
    public var reframedAspect: ReframedAspect? {
        if case let .reframed(aspect, _) = self { aspect } else { nil }
    }

    /// The same mode with a reframe's resolution left to the source.
    var withoutResolution: SphericalExportMode {
        guard case let .reframed(aspect, _) = self else { return self }
        return .reframed(aspect: aspect)
    }

    /// This mode with the resolution of a reframe filled in from its source: the
    /// smallest of `choices` whose frame of a 90° view holds about as many pixels
    /// per degree as the sphere, and the largest when none does or the sphere is
    /// unknown. A reframe that has a resolution, and the whole sphere, stay as
    /// they are.
    ///
    /// - Parameters:
    ///   - sphereWidth: The width of the source's sphere in pixels
    ///     (``defaultEquirectangularSize(for:videoTrackSize:)``); 0 when unknown.
    ///   - choices: The resolutions to choose among, in any order. Without any,
    ///     the mode stays as it is.
    public func resolvingResolution(
        sphereWidth: Int,
        among choices: [ReframedResolution] = [.hd1080, .qhd1440, .uhd2160]
    ) -> SphericalExportMode {
        guard case let .reframed(aspect, nil) = self else { return self }
        return .reframed(aspect: aspect, resolution: .matching(aspect: aspect, sphereWidth: sphereWidth, among: choices))
    }

    /// How the half width of a reframe's image plane relates to the view's. A
    /// frame keeps the vertical extent of the view in 16:9, so a 16:9 export is
    /// what was framed, a narrower one its centre at the same zoom and a wider
    /// one more to both sides. 1 for the whole sphere, which has no viewport.
    public var viewportTangentScale: Double {
        reframedAspect?.viewportTangentScale ?? 1
    }

    /// The sizes a picker offers for a file whose default is `default`: the
    /// default, then every standard width below it.
    static func equirectangularChoices(default size: EquirectangularSize) -> [EquirectangularSize] {
        [size] + standardEquirectangularWidths.filter { $0 < size.width }.map(EquirectangularSize.init(width:))
    }

    /// The equirectangular sizes to offer for a file, largest first: its own,
    /// then every standard width below it, without those wider than
    /// `maximumWidth`.
    ///
    /// - Parameters:
    ///   - size: The size of the file's own sphere.
    ///   - maximumWidth: The widest picture the device can encode; a phone may
    ///     refuse 8K.
    /// - Returns: At least one size: the limit itself when nothing else fits.
    public static func equirectangularChoices(default size: EquirectangularSize, maximumWidth: Int) -> [EquirectangularSize] {
        let fitting = equirectangularChoices(default: size).filter { $0.width <= maximumWidth }
        return fitting.isEmpty ? [EquirectangularSize(width: maximumWidth)] : fitting
    }

    /// This mode as a device writes it whose encoder stops at a width: a sphere
    /// too wide for it, chosen on another device perhaps, becomes the widest
    /// choice that fits. A reframe is unchanged.
    public func fitting(maximumEquirectangularWidth maximum: Int) -> SphericalExportMode {
        guard case let .equirectangular(size) = self, size.width > maximum else { return self }
        return .equirectangular(size: Self.equirectangularChoices(default: size, maximumWidth: maximum)[0])
    }

    /// Whether this is the whole sphere, which has to be written with projection
    /// metadata to be recognised as 360° (``SphericalVideoMetadataWriter``).
    public var isEquirectangular: Bool {
        if case .equirectangular = self { true } else { false }
    }
}
