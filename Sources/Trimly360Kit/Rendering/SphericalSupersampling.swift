//
//  SphericalSupersampling.swift
//  Trimly360Kit
//
//  How much finer the source is than the picture a stitch renders, and so
//  how much larger the kernel should render before shrinking to the output.
//  The kernel takes one bilinear sample per output
//  pixel, with no prefilter or mip level: a filmstrip frame 160 pixels wide
//  through a 3840² lens is a 12× minification, sampled like nearest
//  neighbour — noise, shimmer and moiré on fine detail. Rendering at about
//  the source's own angular resolution and then shrinking with a real
//  filter (Lanczos, in `SphericalFrameRecipe`) removes that.
//
//  Measured at the output's centre, where a viewport's pixels cover the most
//  angle and the minification is largest; a lens's at its axis, where it
//  holds the most pixels per angle. Both ends are the worst case, so the
//  factor is an upper bound for the rest of the frame.
//
//  Pure: Foundation only.
//

import Foundation

nonisolated enum SphericalSupersampling {
    /// Minification the kernel's bilinear sample takes on its own: below
    /// this, a frame renders at its own size.
    static let threshold = 1.5
    /// Largest factor per side.
    static let maximumFactor = 8.0
    /// Largest supersampled frame, in pixels: an 8K sphere's own size, the
    /// largest buffer a 360° export already renders.
    static let maximumPixels = 8192.0 * 4096

    /// Output pixels per radian at the centre of `projection` rendered
    /// `width` pixels wide: a viewport's plane spans `2 · halfWidth` over the
    /// width, and at its centre a unit of plane is `1 + ξ` radians
    /// (`sphericalOutputDirection`); the whole sphere is 2π over the width.
    static func outputPixelsPerRadian(_ projection: SphericalOutputProjection, width: Int) -> Double {
        let width = Double(width)
        guard let viewport = projection.viewportProjection else { return width / (2 * .pi) }
        let span = 2 * viewport.halfWidth * (1 + viewport.xi)
        return span > 0 ? width / span : 0
    }

    /// The factor each side of a `width` × `height` render is enlarged by
    /// before it is shrunk back: the source's pixels per radian over the
    /// output's, when that exceeds `threshold`, within `maximumFactor` and
    /// `maximumPixels`; 1 otherwise (also for any degenerate input).
    static func factor(
        sourcePixelsPerRadian source: Double,
        projection: SphericalOutputProjection,
        width: Int,
        height: Int
    ) -> Double {
        let output = outputPixelsPerRadian(projection, width: width)
        guard source.isFinite, source > 0, output.isFinite, output > 0, width > 0, height > 0 else { return 1 }
        let ratio = source / output
        guard ratio > threshold else { return 1 }
        let budget = (maximumPixels / (Double(width) * Double(height))).squareRoot()
        return max(1, min(ratio, maximumFactor, budget))
    }

    /// The supersampled size of a `width` × `height` render at `factor`,
    /// both sides whole pixels.
    static func size(width: Int, height: Int, factor: Double) -> (width: Int, height: Int) {
        guard factor > 1, factor.isFinite else { return (width, height) }
        return (
            max(width, Int((Double(width) * factor).rounded())),
            max(height, Int((Double(height) * factor).rounded()))
        )
    }
}

nonisolated extension SphericalKernelParameters {
    /// The source's pixels per radian at its densest — a fisheye lens at its
    /// axis, a GoPro face at its centre, an equirectangular picture along
    /// the equator — for textures `textureWidth` pixels wide.
    func sourcePixelsPerRadian(textureWidth: Double) -> Double {
        guard textureWidth.isFinite, textureWidth > 0 else { return 0 }
        return sourceAngularDensity * textureWidth
    }

    /// Pixels per radian per pixel of texture width, from the layout and the
    /// `regions` of its geometry.
    static func sourceAngularDensity(of layout: SphericalLayout, regions: [LensRegion]) -> Double {
        switch layout {
        case let .dualFisheye(_, calibration):
            var densest = 0.0
            for index in 0..<min(2, calibration.lenses.count, regions.count) {
                let lens = calibration.lenses[index]
                // Canvas pixels per radian along the axis: Mei maps θ to
                // fx · θ / (1 + ξ) there, an equidistant lens radius per 100°,
                // Kannala-Brandt fx · θ.
                let canvas: Double = switch calibration.model {
                case .mei: (lens.fx ?? 0) / (1 + (lens.xi ?? 0))
                case .equidistant: (lens.radius ?? 0) * 180 / (100 * .pi)
                case .kannalaBrandt: lens.fx ?? 0
                }
                guard let rect = calibration.frameRect(ofLens: index), rect.width > 0, canvas.isFinite, canvas > 0 else { continue }
                // The kernel maps the lens's canvas rect onto its region of the texture.
                densest = max(densest, canvas * regions[index].width / rect.width)
            }
            return densest
        case let .goProEAC(geometry, _):
            // A face's column is (atan(·) · 4/π + 1) / 2 · face: 2 · face / π
            // per radian at its centre, on a track `trackWidth` wide.
            guard geometry.trackWidth > 0 else { return 0 }
            return 2 * Double(geometry.face) / .pi / Double(geometry.trackWidth)
        case let .equirectangular(bounds):
            let span = 1 - bounds.left - bounds.right
            return span > 0 ? 1 / (2 * .pi * span) : 0
        }
    }
}
