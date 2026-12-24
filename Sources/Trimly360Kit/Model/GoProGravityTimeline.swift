//
//  GoProGravityTimeline.swift
//  Trimly360Kit
//
//  Gravity in the EAC face-table frame, sampled on the source video's clock:
//  what levels each frame of a GoPro recording. Telemetry, not layout: it is
//  read with the attitude, on demand (`GoProMotionReader` →
//  `SphericalMotionData.gravity`); the layout keeps the first sample only
//  (`GoProEACGeometry.startDown`).
//
import Foundation

/// Gravity over a GoPro recording.
///
/// ``viewToCamera(at:)`` levels each frame by it, in place of the one rotation
/// of ``GoProEACGeometry/viewToCamera``.
public nonisolated struct GoProGravityTimeline: Hashable, Sendable {
    /// Gravity at one time.
    public nonisolated struct Sample: Hashable, Sendable {
        /// Seconds on the clock of the source video.
        public let time: Double
        /// The direction of gravity in the face-table frame (x right, y up,
        /// z forward), unit length.
        public let down: Vec3

        /// A sample to rebuild a stored timeline from
        /// (``GoProGravityTimeline/init(cleanSamples:isTruncated:)``).
        public init(time: Double, down: Vec3) {
            self.time = time
            self.down = down
        }
    }

    /// The samples in time order.
    public let samples: [Sample]
    /// Whether the recording goes on after the last sample, because the reader
    /// reached its limit there.
    public let isTruncated: Bool
    /// Where each frame faces, followed through the recording: derived from `samples`, so not part of equality or hash.
    private let headings: HorizonHeadings?

    init(samples: [Sample], isTruncated: Bool = false) {
        self.samples = samples.compactMap { sample in
            guard sample.time.isFinite, let down = SphericalMath.normalized(sample.down) else { return nil }
            return Sample(time: sample.time, down: down)
        }.sorted { $0.time < $1.time }
        self.isTruncated = isTruncated
        headings = Self.headings(of: self.samples)
    }

    /// A timeline from the ``samples`` of an earlier one, read back from a
    /// store of the caller's. They are taken as they are: normalizing them
    /// again could move their last bit.
    ///
    /// Nil unless every number is finite and the times do not go back.
    public init?(cleanSamples samples: [Sample], isTruncated: Bool) {
        var previous = -Double.infinity
        for sample in samples {
            guard sample.time.isFinite, sample.time >= previous,
                  sample.down.x.isFinite, sample.down.y.isFinite, sample.down.z.isFinite else { return nil }
            previous = sample.time
        }
        self.samples = samples
        self.isTruncated = isTruncated
        headings = Self.headings(of: samples)
    }

    public static func == (lhs: GoProGravityTimeline, rhs: GoProGravityTimeline) -> Bool {
        lhs.samples == rhs.samples && lhs.isTruncated == rhs.isTruncated
    }

    public func hash(into hasher: inout Hasher) {
        hasher.combine(samples)
        hasher.combine(isTruncated)
    }

    /// The headings of `samples`, starting where `levelledFrame(down:)` faces.
    private static func headings(of samples: [Sample]) -> HorizonHeadings? {
        guard let first = samples.first, let start = levelledFrame(down: first.down) else { return nil }
        return HorizonHeadings(
            times: samples.map(\.time), downs: samples.map(\.down), forwardAxis: Vec3(0, 0, 1), start: start.column(2)
        )
    }

    /// The time in seconds after which gravity is not known, for a timeline that
    /// was cut short; nil for a complete one, whose last sample also holds for
    /// the frames after it.
    public var coverageEnd: Double? { isTruncated ? samples.last?.time : nil }

    /// Gravity at `seconds`: interpolated between samples, held at the ends; nil
    /// after the end of a timeline cut short.
    func down(at seconds: Double) -> Vec3? {
        guard let first = samples.first, let last = samples.last else { return nil }
        if isTruncated, seconds > last.time { return nil }
        guard seconds.isFinite, seconds > first.time else { return first.down }
        guard seconds < last.time else { return last.down }
        var low = 0, high = samples.count - 1
        while high - low > 1 {
            let mid = (low + high) / 2
            if samples[mid].time <= seconds { low = mid } else { high = mid }
        }
        let a = samples[low], b = samples[high]
        let share = (seconds - a.time) / (b.time - a.time)
        return SphericalMath.normalized(a.down * (1 - share) + b.down * share) ?? a.down
    }

    /// The rotation from the view (x right, y down, z forward) to the
    /// face-table frame (x right, y up, z forward), levelled by the gravity at
    /// `seconds`.
    ///
    /// The view faces the way the recording has been facing: the camera's front
    /// laid level while it is well off vertical, carried through a pitch past
    /// straight up or down rather than turned round. The matrix has determinant
    /// −1, as the y axes of the two frames point opposite ways, so it has no
    /// quaternion.
    ///
    /// - Parameter seconds: Seconds on the clock of the source video. Before the
    ///   first sample, and for a time that is not finite, the first sample
    ///   counts.
    /// - Returns: The rotation; nil without samples, and after
    ///   ``coverageEnd``.
    public func viewToCamera(at seconds: Double) -> Mat3? {
        guard let down = down(at: seconds) else { return nil }
        guard let first = samples.first, seconds > first.time,
              let forward = headings?.forward(at: seconds, down: down) else { return Self.levelledFrame(down: down) }
        return Self.frame(down: down, forward: forward)
    }

    /// Put yaw around gravity, not the camera's tilted vertical axis. Keep
    /// the camera's front projected onto the horizon; this levels pitch/roll
    /// without locking heading. EAC's y is up, so this frame has determinant -1.
    /// `down` is a unit vector in the face-table frame. The levelling of one
    /// pose: the layout's first frame, the timeline's first frame, and every
    /// frame of it whose front is well off vertical (`HorizonHeadings`).
    static func levelledFrame(down: Vec3) -> Mat3? {
        func level(_ axis: Vec3) -> Vec3? {
            SphericalMath.normalized(axis - down * (axis * down).sum())
        }
        guard let forward = level(Vec3(0, 0, 1)) ?? level(Vec3(1, 0, 0)) else { return nil }
        return frame(down: down, forward: forward)
    }

    /// The EAC view frame (y up, determinant −1) with down `down` and forward
    /// `forward`, both unit and perpendicular.
    private static func frame(down: Vec3, forward: Vec3) -> Mat3 {
        let right = Vec3(
            forward.y * down.z - forward.z * down.y,
            forward.z * down.x - forward.x * down.z,
            forward.x * down.y - forward.y * down.x
        )
        return Mat3(columns: right, down, forward)
    }
}
