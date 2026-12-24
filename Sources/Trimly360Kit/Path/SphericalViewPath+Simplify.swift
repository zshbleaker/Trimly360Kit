//
//  SphericalViewPath+Simplify.swift
//  Trimly360Kit
//
//  Keeping a recording small: Ramer–Douglas–Peucker over the keys with an angular error — how far apart two views
//  are is the angle between their orientations, or the difference of their
//  FOVs when that is larger. Every dropped key's view stays within the
//  tolerance of the simplified path at its time.
//
//  A holding key is a jump, not a sample of a motion: it and the key after
//  it are always kept, and only the keys inside an easing run can go. A
//  hold that repeats the hold before it says nothing and is dropped.
//
//  The kept keys are a subset of the path's, already on its 0.01° grid, so
//  storing the result adds no error of its own.
//

import Foundation

nonisolated extension SphericalViewPath {
    /// The relative camera rotation or the FOV difference, whichever is
    /// larger, in degrees. Yaw can rotate the image even at a pole.
    static func distanceDegrees(_ a: SphericalView, _ b: SphericalView) -> Double {
        let degree = Double.pi / 180
        let halfYaw = yawDelta(from: a.yawDegrees, to: b.yawDegrees) * degree / 2
        let halfPitch = (b.pitchDegrees - a.pitchDegrees) * degree / 2
        // The relative Ry · Rx rotation has the same angle as
        // Ry(Δyaw) · Rx(Δpitch). Use the quaternion's scalar and vector norm
        // to keep the angle accurate near both zero and a half turn.
        let cosYaw = cos(halfYaw)
        let scalar = cosYaw * cos(halfPitch)
        let vectorLength = hypot(sin(halfYaw), cosYaw * sin(halfPitch))
        let rotation = 2 * atan2(vectorLength, abs(scalar)) / degree
        return max(rotation, abs(a.fovDegrees - b.fovDegrees))
    }

    /// The path with every key dropped that the motion around it shows to
    /// within `toleranceDegrees`; a negative tolerance or one that is not a
    /// number is zero. With `maximumKeys`, a result with more keys is
    /// simplified again at twice the tolerance until it fits or the
    /// tolerance passes any angle two views can be apart — widened, never
    /// truncated.
    func simplified(toleranceDegrees: Double, maximumKeys: Int? = nil) -> SphericalViewPath {
        var tolerance = toleranceDegrees.isNaN ? 0 : max(toleranceDegrees, 0)
        var result = simplifiedOnce(tolerance: tolerance)
        guard let maximumKeys else { return result }
        while result.keys.count > maximumKeys, tolerance < 360 {
            tolerance = max(tolerance * 2, 0.1)
            result = simplifiedOnce(tolerance: tolerance)
        }
        return result
    }

    private func simplifiedOnce(tolerance: Double) -> SphericalViewPath {
        guard !isConstant else { return self }
        var keep = [Bool](repeating: false, count: keys.count)
        var runStart = 0
        for index in keys.indices where !keys[index].easesToNext || index == keys.count - 1 {
            keep[runStart] = true
            keep[index] = true
            markKept(in: runStart, index, tolerance: tolerance, keep: &keep)
            runStart = index + 1
        }
        var kept: [Key] = []
        for (index, key) in keys.enumerated() where keep[index] {
            if let last = kept.last, !last.easesToNext, !key.easesToNext, last.view == key.view { continue }
            kept.append(key)
        }
        return SphericalViewPath(keys: kept) ?? self
    }

    /// Ramer–Douglas–Peucker over the easing run `first ... last`.
    private func markKept(in first: Int, _ last: Int, tolerance: Double, keep: inout [Bool]) {
        var stack = [(first, last)]
        while let (start, end) = stack.popLast() {
            guard end > start + 1 else { continue }
            let from = keys[start], to = keys[end]
            var worst = (error: -1.0, index: start)
            for index in (start + 1)..<end {
                let fraction = (keys[index].time - from.time) / (to.time - from.time)
                let chord = Self.interpolate(from.view, to.view, fraction: fraction)
                let error = Self.distanceDegrees(chord, keys[index].view)
                if error > worst.error { worst = (error, index) }
            }
            if worst.error > tolerance {
                keep[worst.index] = true
                stack.append((start, worst.index))
                stack.append((worst.index, end))
            }
        }
    }
}
