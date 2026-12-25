//
//  LensBlend.swift
//  Trimly360Kit
//
//  How the two lenses of a fisheye pair share an output pixel (raw360-formats
//  `docs/stitching-math.md`, "Blending"): each lens weighs
//  `1 − smoothstep(blendStart, blendEnd, θ)`, the weights of a pixel are made
//  to add up to 1, and where no lens has weight but one sees the direction,
//  the lens closer to its axis is taken alone.
//

import Foundation

nonisolated enum LensBlend {
    /// How much a lens counts for a direction `thetaDegrees` off its axis,
    /// before the weights of the two lenses are made to add up to 1: 1 up to
    /// `start`, 0 from `end`, a smooth S between. By default the blend of the
    /// Insta360 cameras: 0.5 at 90°, the middle of the seam.
    static func weight(
        thetaDegrees: Double,
        start: Double = LensProjection.insta360BlendStart,
        end: Double = LensProjection.insta360BlendEnd
    ) -> Double {
        1 - SphericalMath.smoothstep(start, end, thetaDegrees)
    }

    /// One lens that sees a direction: its index, how far off its axis the
    /// direction is (degrees) and its raw blend weight.
    typealias Candidate = (index: Int, theta: Double, weight: Double)

    /// The share of each lens in the pixel: the raw weights made to add up to
    /// 1, lenses of weight 0 left out (a lens past the blend adds nothing, so
    /// it is not read for nothing); when no lens has weight, the one closest
    /// to its axis alone; empty when no lens sees the direction.
    static func resolve(_ candidates: [Candidate]) -> [(index: Int, weight: Double)] {
        let total = candidates.reduce(0.0) { $0 + $1.weight }
        if total > 0 {
            return candidates.filter { $0.weight > 0 }.map { (index: $0.index, weight: $0.weight / total) }
        }
        guard let closest = candidates.min(by: { $0.theta < $1.theta }) else { return [] }
        return [(index: closest.index, weight: 1)]
    }
}
