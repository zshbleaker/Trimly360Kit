//
//  SphericalImmersiveControlsPlacement.swift
//  Trimly360Kit
//
//  Where the controls of an immersed viewer stand (visionOS). In a picture
//  that is all round them a viewer may face anywhere, so a panel with a fixed
//  place is soon behind them, and showing it there shows them nothing.
//
//  The panel opens before the viewer, below the line of sight, and then keeps
//  its place in the world: one fixed to the head cannot be looked at, only
//  chased. What counts is where it is seen: once that is no longer the lower
//  middle of the picture — the head turned, or moved — it comes round to the
//  front and rests again. It moves about
//  the viewer at its distance, never through them.
//
//  Scene frame (RealityKit's): x right, y up, −z ahead, metres. Pure:
//  Foundation and simd only.
//

import Foundation
import simd

/// Where a panel of controls stands for a viewer whom a 360° picture surrounds: before
/// them and below their line of sight, still in the world until they turn or walk away
/// from it, and then coming round to their front again.
///
/// Lengths are metres and the frame is RealityKit's: x right, y up, −z ahead.
public nonisolated struct SphericalImmersiveControlsPlacement: Hashable, Sendable {
    /// The viewer's head: where it is and which way it faces.
    public struct Head: Hashable, Sendable {
        /// Where the head is.
        public let position: Vec3
        /// Where the face points, unit length.
        public let ahead: Vec3
        /// Where the right ear points, unit length.
        public let right: Vec3

        /// A head, from a device pose.
        public init(position: Vec3, ahead: Vec3, right: Vec3) {
            self.position = position
            self.ahead = ahead
            self.right = right
        }

        /// Radians to the right of −z. Facing straight up or down, where the
        /// face has none, the ears tell.
        var bearing: Double {
            ahead.x * ahead.x + ahead.z * ahead.z > 0.04 ? atan2(ahead.x, -ahead.z) : atan2(right.z, right.x)
        }

        /// This head in the frame of a viewer who stood at `opening`, level:
        /// their heading is −z and their place, but for its height, the origin.
        public func seen(from opening: Head) -> Head {
            let turn = simd_quatd(angle: opening.bearing, axis: Vec3(0, 1, 0))
            let origin = Vec3(opening.position.x, 0, opening.position.z)
            return Head(position: turn.act(position - origin), ahead: turn.act(ahead), right: turn.act(right))
        }

        var pitch: Double { asin(min(1, max(-1, ahead.y))) }
    }

    /// Metres: where the system puts a window.
    static let distance = 1.3
    private static let belowSight = 18 * SphericalMath.degree
    /// Where it may be seen from a head that has turned or moved since: all
    /// of its 30° in the picture (a simulator can show as little as 44° to
    /// either side and 28° up and down) and off the middle of it, yet still
    /// when the head nods to it.
    private static let aside = 20 * SphericalMath.degree
    private static let below = (-4 * SphericalMath.degree)...(25 * SphericalMath.degree)
    /// How far the head may move: it then looks larger or smaller.
    private static let stride = 0.3
    /// Seconds in which it covers most of the way round.
    private static let pace = 0.15

    /// The head's place it stands round, and where it is seen from there.
    private var centre: Vec3
    private(set) var bearing: Double
    private(set) var pitch: Double
    /// Whether the panel is coming round to the front.
    public private(set) var isMoving = false

    /// A panel that opens before `head`.
    public init(before head: Head) {
        centre = head.position
        bearing = head.bearing
        pitch = head.pitch - Self.belowSight
    }

    /// Where the middle of the panel is.
    public var position: Vec3 { centre + Self.distance * Self.direction(bearing, pitch) }

    /// The rotation of a panel whose face looks along its +z: it faces the viewer,
    /// its top the way the viewer's is.
    public var orientation: simd_quatd {
        simd_quatd(angle: -bearing, axis: Vec3(0, 1, 0)) * simd_quatd(angle: pitch, axis: Vec3(1, 0, 0))
    }

    /// Moves the panel on: `seconds` went by, and the head is at `head` now. Call it
    /// for every frame.
    public mutating func follow(_ head: Head, seconds: Double) {
        guard seconds.isFinite, seconds > 0 else { return }
        // Past straight down under a head that looks there: below its sight
        // is then behind its feet, and the panel's top still the viewer's up.
        let restPitch = head.pitch - Self.belowSight
        let turn = (head.bearing - bearing).remainder(dividingBy: 2 * .pi)
        let off = simd_dot(Self.direction(bearing, pitch), Self.direction(head.bearing, restPitch))
        let angle = acos(min(1, max(-1, off)))
        let walk = head.position - centre
        // Seen straight down, a turn of the viewer turns the panel on its
        // side and moves it little: the bearing counts by itself.
        if !isMoving {
            isMoving = abs(turn) > Self.aside || isOutOfPlace(for: head) || simd_length(walk) > Self.stride
        }
        guard isMoving else { return }
        let share = 1 - exp(-seconds / Self.pace)
        bearing += turn * share
        pitch += (restPitch - pitch) * share
        centre += walk * share
        if angle < SphericalMath.degree, abs(turn) < SphericalMath.degree, simd_length(walk) < 0.02 { isMoving = false }
    }

    /// Whether `head`, held level, sees it outside `aside` and `below`.
    private func isOutOfPlace(for head: Head) -> Bool {
        let ahead = Self.direction(head.bearing, head.pitch)
        let right = Vec3(cos(head.bearing), 0, sin(head.bearing))
        let away = position - head.position
        let depth = simd_dot(away, ahead)
        let across = atan2(simd_dot(away, right), depth)
        let down = atan2(-simd_dot(away, simd_cross(right, ahead)), depth)
        return abs(across) > Self.aside || !Self.below.contains(down)
    }

    private static func direction(_ bearing: Double, _ pitch: Double) -> Vec3 {
        Vec3(sin(bearing) * cos(pitch), sin(pitch), -cos(bearing) * cos(pitch))
    }
}
