//
//  SphericalSourceDensity.swift
//  Trimly360Kit
//
//  How fine the source of each layout is at its densest, which says how much
//  larger a render has to be before it is shrunk (`SphericalSupersampling`).
//

import Foundation

nonisolated extension SphericalLayout {
    /// The source's pixels per radian at its densest, per pixel of texture
    /// width, from the layout and the `regions` of its geometry.
    func sourceAngularDensity(regions: [LensRegion]) -> Double {
        switch self {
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
