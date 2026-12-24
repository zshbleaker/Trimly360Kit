//
//  HorizonHeadings.swift
//  Trimly360Kit
//
//  Where a horizon-levelled picture faces, followed through a recording.
//  Levelling one pose lays the camera's forward axis on
//  the horizon (`Leveling.levelled`,
//  `GoProGravityTimeline.levelledFrame`). That is exact while the axis is
//  well off vertical, but it has nowhere to point when the axis stands
//  straight up or down, and either side of vertical it points opposite ways:
//  a camera pitched up 89° and one pitched up 91° would face the world in
//  opposite directions, so a picture levelled frame by frame would turn 180°
//  in one frame. No rule that looks at one pose alone can avoid that somewhere
//  (a levelling of every attitude is a map SO(3) → SO(2) that would have to
//  be continuous; none is), so the heading is followed instead:
//
//  - Well off vertical (the axis 30° or more from it) the heading is the
//    axis laid level — exactly, so a tilted or rolling camera
//    keeps facing where it faces, through any barrel roll.
//  - Near vertical the heading is carried from the sample before by the
//    smallest turn that takes its gravity to this one's: pitching through
//    the zenith keeps facing the way it was going, spinning about a vertical
//    axis turns with the camera.
//  - Between the two, the carried heading is pulled toward the laid-level
//    axis — on whichever side of it the carried heading already is — faster
//    the farther the axis is from vertical, so it reaches it smoothly.
//
//  The heading after a pass through vertical is the axis laid level turned
//  half a turn, and stays so until the camera comes back the way it went:
//  continuity, not the pose alone, says which. The headings are in the
//  moving body's own frame, so the same table serves any renderer at any
//  time (`forward(at:down:)` interpolates between samples).
//
//  Pure logic: Foundation and simd only.
//

import Foundation
import simd

nonisolated struct HorizonHeadings: Sendable {
    /// The body's own axis the picture looks along, unit length.
    let axis: Vec3
    /// Source seconds of each sample, not decreasing.
    let times: [Double]
    /// The levelled forward at each sample, in the body's frame: unit length,
    /// perpendicular to that sample's gravity.
    let forwards: [Vec3]

    /// The axis laid level is the heading once it is this far from vertical
    /// (the sine of its angle from gravity: 30°).
    static let followsAxisFrom = 0.5
    /// Closer to vertical than this (10°) the heading is only carried.
    static let carriesBelow = sin(10 * Double.pi / 180)
    /// How fast the carried heading is pulled to the axis laid level halfway
    /// through the band between, per second.
    static let pullRate = 4.0

    /// The headings of a body whose gravity, in its own frame, is `downs`
    /// (unit length) at `times`, looking along `forwardAxis` (its frame), and
    /// facing `start` (unit, level) at the first sample — the levelling rule
    /// of a single pose, so the first frame is levelled as a still of it would
    /// be. Nil for no samples, counts that disagree, or an axis without direction.
    init?(times: [Double], downs: [Vec3], forwardAxis: Vec3, start: Vec3) {
        guard !times.isEmpty, times.count == downs.count,
              let axis = SphericalMath.normalized(forwardAxis),
              simd_length(start) > 0.5 else { return nil }
        var forwards: [Vec3] = []
        forwards.reserveCapacity(times.count)
        // Taken as it is: the first frame keeps the single-pose rule to the bit.
        var heading = start
        forwards.append(heading)
        for index in 1..<times.count {
            let down = downs[index]
            heading = Self.carried(heading, from: downs[index - 1], to: down)
            let along = axis - down * (axis * down).sum()
            let offVertical = simd_length(along)
            let pull = Self.pull(offVertical: offVertical, seconds: times[index] - times[index - 1])
            if pull > 0, let level = SphericalMath.normalized(along) {
                let target = (level * heading).sum() < 0 ? -level : level
                heading = pull >= 1 ? target : (Self.laidLevel(heading * (1 - pull) + target * pull, down: down) ?? target)
            }
            forwards.append(heading)
        }
        self.axis = axis
        self.times = times
        self.forwards = forwards
    }

    /// The levelled forward at `seconds` for a body whose gravity is `down`
    /// (its frame, unit) then. Where the axis is well off vertical it is the
    /// axis laid level against `down` exactly, on the side the samples
    /// around are; nearer vertical, those samples' headings interpolated and
    /// laid level. Before the first sample, the first heading as it is (the
    /// caller's gravity there is the first sample's). Nil only when nothing
    /// has a direction.
    func forward(at seconds: Double, down: Vec3) -> Vec3? {
        let last = times.count - 1
        guard seconds.isFinite, seconds > times[0] else { return forwards[0] }
        var carried: Vec3?
        if seconds >= times[last] {
            carried = Self.laidLevel(forwards[last], down: down)
        } else {
            var low = 0, high = last
            while high - low > 1 {
                let mid = (low + high) / 2
                if times[mid] <= seconds { low = mid } else { high = mid }
            }
            let span = times[high] - times[low]
            let share = span > 0 ? (seconds - times[low]) / span : 0
            carried = Self.laidLevel(forwards[low] * (1 - share) + forwards[high] * share, down: down)
                ?? Self.laidLevel(forwards[low], down: down)
        }
        let along = axis - down * (axis * down).sum()
        guard simd_length(along) >= Self.followsAxisFrom, let level = SphericalMath.normalized(along) else { return carried }
        guard let carried else { return level }
        return (level * carried).sum() < 0 ? -level : level
    }

    /// The share of the way from the carried heading to the axis laid level
    /// one step of `seconds` covers, for an axis `offVertical` (the sine of
    /// its angle from gravity): all of it from `followsAxisFrom`, none below
    /// `carriesBelow`, a rate that rises without bound between.
    static func pull(offVertical: Double, seconds: Double) -> Double {
        guard offVertical > carriesBelow else { return 0 }
        guard offVertical < followsAxisFrom else { return 1 }
        let x = (offVertical - carriesBelow) / (followsAxisFrom - carriesBelow)
        let s = x * x * (3 - 2 * x)
        return 1 - exp(-pullRate * s / (1 - s) * max(0, seconds))
    }

    /// `heading` turned by the smallest rotation taking `from` to `to` (both
    /// unit), laid level against `to`.
    static func carried(_ heading: Vec3, from: Vec3, to: Vec3) -> Vec3 {
        let cosine = (from * to).sum()
        let axis = Vec3(
            from.y * to.z - from.z * to.y,
            from.z * to.x - from.x * to.z,
            from.x * to.y - from.y * to.x
        )
        // Gravity does not flip between two samples; if it seems to, keep the heading.
        guard cosine > -0.999 else { return laidLevel(heading, down: to) ?? heading }
        let across = Vec3(
            axis.y * heading.z - axis.z * heading.y,
            axis.z * heading.x - axis.x * heading.z,
            axis.x * heading.y - axis.y * heading.x
        )
        let turned = heading * cosine + across + axis * ((axis * heading).sum() / (1 + cosine))
        return laidLevel(turned, down: to) ?? heading
    }

    /// `vector` with its part along `down` (unit) taken out, unit length; nil
    /// when nothing is left.
    static func laidLevel(_ vector: Vec3, down: Vec3) -> Vec3? {
        SphericalMath.normalized(vector - down * (vector * down).sum())
    }
}
