//
//  SphericalMotionData.swift
//  Trimly360Kit
//
//  A recording's telemetry as a renderer takes it: read once on demand
//  (`SphericalMotionReader`), never part of the layout. The camera's attitude
//  and its smoothed copy drive stabilization and horizon lock; a GoPro's
//  gravity timeline levels each of its frames.
//
//  A value: equality and hash are a digest of what was read, computed once with
//  the data, so comparing two is cheap and two reads of one file are equal.
//
//  Pure logic: Foundation, simd and CryptoKit only.
//

import CryptoKit
import Foundation
import simd

/// The telemetry of one recording.
///
/// ``track`` and ``gravity`` are independent: a GoPro file can have gravity and
/// no attitude, which levels its frames but cannot stabilize them. Two values are
/// equal when every number in them is; comparing is cheap, however long the
/// recording.
public nonisolated struct SphericalMotionData: Hashable, Sendable {
    /// Seconds of the stabilizing low-pass (`SphericalMotionTrack.smoothed`).
    static let smoothingTimeConstant = 0.6

    /// The camera's attitude over the recording; nil when it has gravity only.
    public let track: SphericalMotionTrack?
    /// `track` smoothed for stabilization, computed once with it.
    let smoothed: SphericalMotionTrack?
    /// A GoPro's gravity over the recording, which levels each of its frames; nil
    /// for the other cameras and for a file without it.
    public let gravity: GoProGravityTimeline?
    /// SHA-256 of the samples: the value's identity.
    let id: Data
    /// Horizon-lock headings, made on first use for each mount.
    private let headings = HorizonHeadingTables()

    /// Telemetry rebuilt from a store of the caller's. It smooths the track,
    /// which takes a moment for a long recording.
    public init(track: SphericalMotionTrack?, gravity: GoProGravityTimeline? = nil) {
        self.track = track
        self.smoothed = track?.smoothed(timeConstant: Self.smoothingTimeConstant)
        self.gravity = gravity
        self.id = Self.digest(track: track, gravity: gravity)
    }

    /// Whether stabilization and horizon lock have an attitude to follow.
    public var hasAttitude: Bool { track != nil }

    /// The time in seconds after which the attitude is not known, for a track
    /// that was cut short; nil when it covers the recording, or there is none.
    public var attitudeEndsAt: Double? {
        guard let track, track.isTruncated else { return nil }
        return track.endTime
    }

    /// The rotation from the view to the camera's own frame at `seconds`,
    /// following the recorded attitude: what stands in for
    /// ``SphericalGeometry/motionMount`` when a picture is stabilized or kept
    /// level. ``SphericalGeometry`` says how to apply it.
    ///
    /// The picture is seen through a virtual camera. With neither option it is
    /// fixed to the real one and the result is the mount.
    ///
    /// The first call with `horizonLocked` for a geometry walks the whole track
    /// once and keeps the result with the data; later calls are cheap. It may be
    /// called from several threads.
    ///
    /// - Parameters:
    ///   - seconds: Seconds on the clock of the source video.
    ///   - geometry: The geometry of the same file's layout. Do not put the
    ///     direction the user looks in into it: multiply that on the right of
    ///     the result.
    ///   - stabilized: Whether the virtual camera follows the smoothed attitude,
    ///     without the shake, instead of the camera's own.
    ///   - horizonLocked: Whether the virtual camera is kept level. It faces the
    ///     way the recording has been facing, also through a pitch past straight
    ///     up or down.
    /// - Returns: The rotation; nil without an attitude, and after
    ///   ``attitudeEndsAt``, where the mount is the one to use.
    public func cameraFromView(
        at seconds: Double, geometry: SphericalGeometry, stabilized: Bool, horizonLocked: Bool
    ) -> Mat3? {
        guard let track, let smoothed, track.covers(seconds) else { return nil }
        // From the layout's geometry, not a parameter of its own: the headings
        // are kept per mount, so a rotation that changed from frame to frame
        // would grow their table without end.
        let mount = geometry.motionMount
        let camera = track.rotation(at: seconds)
        let carrier = stabilized ? smoothed.rotation(at: seconds) : camera
        var virtual = carrier * mount
        if horizonLocked {
            // Followed through the recording, not levelled one frame at a
            // time: one pose cannot say which way to face past straight up
            // or down (`HorizonHeadings`).
            let down = carrier.transposed * track.worldDown
            if let forward = horizonHeadings(stabilized: stabilized, mount: mount)?.forward(at: seconds, down: down) {
                virtual = Leveling.levelled(virtual, down: track.worldDown, forward: carrier * forward)
            } else {
                virtual = Leveling.levelled(virtual, down: track.worldDown)
            }
        }
        return camera.transposed * virtual
    }

    /// Where horizon lock faces through the recording, in the attitude's
    /// own frame, for a picture mounted by `mount` (view → camera) on the
    /// camera's attitude or on its smoothed copy: `HorizonHeadings`, made
    /// once per mount and kept. The first sample faces where levelling that
    /// one pose does (`Leveling.levelled`).
    private func horizonHeadings(stabilized: Bool, mount: Mat3) -> HorizonHeadings? {
        guard let attitude = stabilized ? smoothed : track, let worldDown = track?.worldDown else { return nil }
        return headings.table(for: HorizonHeadingTables.Key(mount: mount, stabilized: stabilized)) {
            let samples = attitude.samples
            let rotations = samples.map { Mat3($0.attitude) }
            let start = rotations[0].transposed
                * Leveling.levelled(rotations[0] * mount, down: worldDown).column(2)
            return HorizonHeadings(
                times: samples.map(\.time),
                downs: rotations.map { $0.transposed * worldDown },
                forwardAxis: mount.column(2),
                start: start
            )
        }
    }

    public static func == (lhs: SphericalMotionData, rhs: SphericalMotionData) -> Bool { lhs.id == rhs.id }
    public func hash(into hasher: inout Hasher) { hasher.combine(id) }

    /// Every number read, in order, each part counted so two different
    /// splits never hash alike. The smoothed copy follows from the track.
    private static func digest(track: SphericalMotionTrack?, gravity: GoProGravityTimeline?) -> Data {
        var numbers: [Double] = []
        numbers.reserveCapacity(4 + 5 * (track?.samples.count ?? 0) + 4 * (gravity?.samples.count ?? 0))
        if let track {
            numbers += [Double(track.samples.count), track.worldDown.x, track.worldDown.y, track.worldDown.z]
            // Only a truncated track adds this.
            if track.isTruncated { numbers.append(-2) }
            for sample in track.samples {
                let q = sample.attitude.vector
                numbers += [sample.time, q.x, q.y, q.z, q.w]
            }
        } else {
            numbers.append(-1)
        }
        if let gravity {
            numbers.append(Double(gravity.samples.count))
            if gravity.isTruncated { numbers.append(-2) }
            for sample in gravity.samples {
                numbers += [sample.time, sample.down.x, sample.down.y, sample.down.z]
            }
        } else {
            numbers.append(-1)
        }
        return numbers.withUnsafeBytes { Data(SHA256.hash(data: $0)) }
    }
}

/// The heading tables of one `SphericalMotionData`, by mount. A box, not
/// part of the value: equality and hash stay the digest's, and copies of the
/// value share what has been made.
///
/// Safety: `tables` is read and written only while `lock` is held, and the lock
/// deliberately stays held across `make()` so a table is built once per key;
/// a `Mutex` must not wrap that callback.
nonisolated final class HorizonHeadingTables: @unchecked Sendable {
    struct Key: Hashable {
        let mount: Mat3
        let stabilized: Bool
    }

    private let lock = NSLock()
    private var tables: [Key: HorizonHeadings?] = [:]

    func table(for key: Key, make: () -> HorizonHeadings?) -> HorizonHeadings? {
        lock.lock()
        defer { lock.unlock() }
        if let made = tables[key] { return made }
        let made = make()
        tables[key] = made
        return made
    }
}
