//
//  SphericalMotionTrack.swift
//  Trimly360Kit
//
//  How a 360° camera turned while it recorded: its attitude over source time,
//  as the rotation from its own frame to a world frame that stays put, and
//  where gravity points in that world. Each camera writes this its own way —
//  an Insta360 raw gyroscope and accelerometer (`Insta360MotionReader` fuses
//  them), a GoPro the CORI quaternions of its GPMF, an Osmo 360 the fused
//  attitude of each frame's `djmd` record — and the readers bring it into the
//  frame a layout's stitch already turns (`SphericalGeometry.motionMount`):
//  an Insta360's body frame, a GoPro's image frame, an Osmo 360's IMU frame.
//  What the attitude is for is `SphericalMotionData.cameraFromView`; this type
//  only holds and interpolates it.
//
//  Pure logic: Foundation and simd only.
//

import Foundation
import simd

nonisolated extension Mat3 {
    /// The rotation matrix of the unit quaternion `q`.
    init(_ q: simd_quatd) {
        self = Mat3.quaternion(w: q.real, x: q.imag.x, y: q.imag.y, z: q.imag.z) ?? .identity
    }

    /// The quaternion of this matrix, a proper rotation.
    var rotationQuaternion: simd_quatd {
        simd_normalize(simd_quatd(simd_double3x3(columns: (column(0), column(1), column(2)))))
    }
}

/// How a camera turned while it recorded.
///
/// An attitude is the rotation from the camera's frame to a world frame that
/// stays put. The camera's frame is an Insta360's body frame (x right, y down,
/// z along lens 0), an Osmo 360's IMU frame (x forward, y left, z up) or a
/// GoPro's image frame (x right, y down, z forward);
/// ``SphericalGeometry/motionMount`` turns the view into it.
///
/// The world frame is each camera's own. Only ``worldDown`` is known in it: its
/// heading is arbitrary, so use the difference between two attitudes.
public nonisolated struct SphericalMotionTrack: Sendable {
    /// The attitude at one time.
    public nonisolated struct Sample: Sendable {
        /// Seconds on the clock of the source video: 0 is its first frame. A
        /// sample can be a little before it.
        public internal(set) var time: Double
        /// The rotation from the camera's frame to the world frame, a unit
        /// quaternion.
        public internal(set) var attitude: simd_quatd

        /// A sample to rebuild a stored track from
        /// (``SphericalMotionTrack/init(cleanSamples:worldDown:isTruncated:)``).
        public init(time: Double, attitude: simd_quatd) {
            self.time = time
            self.attitude = attitude
        }
    }

    /// In time order, one per time, each attitude on the same side of the
    /// quaternion sphere as the one before it (so interpolation never takes
    /// the long way round).
    public let samples: [Sample]
    /// Gravity in the world frame, unit length.
    public let worldDown: Vec3
    /// Whether the recording goes on past ``endTime``, because the reader reached
    /// its limit there. Past it the track knows nothing: use the layout's own
    /// levelling rather than the last attitude.
    public let isTruncated: Bool

    /// The track of `samples` — sorted, deduplicated by time, the broken ones
    /// (not finite, no direction) left out — or nil when fewer than two
    /// usable samples remain, or `worldDown` has no direction.
    init?(samples: [Sample], worldDown: Vec3, isTruncated: Bool = false) {
        guard let down = SphericalMath.normalized(worldDown) else { return nil }
        var usable: [Sample] = []
        usable.reserveCapacity(samples.count)
        for sample in samples {
            let q = sample.attitude.vector
            let length = simd_length(q)
            guard sample.time.isFinite, length.isFinite, length > 1e-6 else { continue }
            usable.append(Sample(time: sample.time, attitude: simd_quatd(vector: q / length)))
        }
        usable.sort { $0.time < $1.time }
        var clean: [Sample] = []
        clean.reserveCapacity(usable.count)
        for sample in usable {
            guard let previous = clean.last else { clean.append(sample); continue }
            guard sample.time > previous.time else { continue }
            var next = sample
            if simd_dot(previous.attitude.vector, next.attitude.vector) < 0 {
                next.attitude = simd_quatd(vector: -next.attitude.vector)
            }
            clean.append(next)
        }
        guard clean.count >= 2 else { return nil }
        self.samples = clean
        self.worldDown = down
        self.isTruncated = isTruncated
    }

    /// A track from the ``samples`` of an earlier one, read back from a store of
    /// the caller's. They are taken as they are, not normalized a second time,
    /// so that the ``SphericalMotionData`` made from them equals the one that was
    /// stored.
    ///
    /// Nil unless there are two or more, in strictly increasing finite time,
    /// every number finite.
    public init?(cleanSamples samples: [Sample], worldDown: Vec3, isTruncated: Bool) {
        guard samples.count >= 2, worldDown.x.isFinite, worldDown.y.isFinite, worldDown.z.isFinite else { return nil }
        var previous = -Double.infinity
        for sample in samples {
            let q = sample.attitude.vector
            guard sample.time.isFinite, sample.time > previous,
                  q.x.isFinite, q.y.isFinite, q.z.isFinite, q.w.isFinite else { return nil }
            previous = sample.time
        }
        self.samples = samples
        self.worldDown = worldDown
        self.isTruncated = isTruncated
    }

    /// The time of the first sample, in seconds.
    public var startTime: Double { samples[0].time }
    /// The time of the last sample, in seconds.
    public var endTime: Double { samples[samples.count - 1].time }

    /// Whether the track has data at `seconds`: always for a complete track
    /// (its ends are held, the IMU's first and last stamps sit a frame or two
    /// off the video's), up to `endTime` for a truncated one.
    func covers(_ seconds: Double) -> Bool {
        !isTruncated || seconds <= endTime
    }

    /// The attitude at `seconds`, interpolated between the samples around it.
    ///
    /// The ends of the track are held: the motion sensors start and stop a frame
    /// or two off the video. Nil past ``endTime`` of a track that was cut short
    /// (``isTruncated``), and for a time that is not finite.
    public func attitudeIfCovered(at seconds: Double) -> simd_quatd? {
        guard seconds.isFinite, covers(seconds) else { return nil }
        return attitude(at: seconds)
    }

    /// The attitude at `seconds`: the nearest end outside the track, the
    /// spherical interpolation of the samples around it inside.
    func attitude(at seconds: Double) -> simd_quatd {
        guard seconds.isFinite, seconds > startTime else { return samples[0].attitude }
        guard seconds < endTime else { return samples[samples.count - 1].attitude }
        var low = 0, high = samples.count - 1
        while high - low > 1 {
            let mid = (low + high) / 2
            if samples[mid].time <= seconds { low = mid } else { high = mid }
        }
        let a = samples[low], b = samples[high]
        let share = (seconds - a.time) / (b.time - a.time)
        return simd_slerp(a.attitude, b.attitude, share)
    }

    /// The attitude at `seconds` as a matrix: camera frame → world frame.
    func rotation(at seconds: Double) -> Mat3 {
        Mat3(attitude(at: seconds))
    }

    /// The same motion with the shake taken out: a first-order low-pass of
    /// time constant `timeConstant` seconds run forward, then backward over
    /// the forward result, so the smoothed attitude neither lags nor leads a
    /// deliberate turn. A 360° picture has no edge to crop, so however far
    /// this strays from the camera during a fast pan, there is still a picture
    /// to show.
    ///
    /// The filter steps along the rotation that is left between it and the
    /// camera, followed continuously rather than taken anew as the shortest
    /// one each sample: in a spin fast enough that the filter falls more than
    /// half a turn behind (400°/s at 0.6 s) the shortest way round flips to the
    /// other side, and the smoothed camera would turn back against the spin.
    func smoothed(timeConstant: Double) -> SphericalMotionTrack {
        guard timeConstant.isFinite, timeConstant > 0 else { return self }
        let forward = Self.lowPass(samples, order: Array(samples.indices), timeConstant: timeConstant)
        let backward = Self.lowPass(forward, order: Array(samples.indices.reversed()), timeConstant: timeConstant)
        return SphericalMotionTrack(samples: backward, worldDown: worldDown, isTruncated: isTruncated) ?? self
    }

    /// One pass of the low-pass over `input` in the order of `order`: the
    /// state turns `gain` of the way along the remaining rotation `e` (its
    /// rotation vector, in the state's frame). What remains after a step is
    /// `(1 − gain) · e`, which predicts the next sample's `e`; of the turns
    /// that reach the next sample (`e` plus whole turns about its axis), the
    /// one nearest that prediction is taken. While the filter is less than
    /// half a turn behind that is the shortest one — `simd_slerp`'s step.
    private static func lowPass(_ input: [Sample], order: [Int], timeConstant: Double) -> [Sample] {
        var output = input
        guard let first = order.first else { return output }
        var state = input[first].attitude
        var predicted = SIMD3<Double>.zero
        var previousTime = input[first].time
        for index in order.dropFirst() {
            let sample = input[index]
            let gain = Self.gain(abs(sample.time - previousTime), timeConstant)
            previousTime = sample.time
            let remaining = continuousRotationVector(simd_inverse(state) * sample.attitude, near: predicted)
            state = simd_normalize(state * exponential(gain * remaining))
            predicted = (1 - gain) * remaining
            output[index].attitude = state
        }
        return output
    }

    /// The rotation vector of `rotation` nearest `reference`: its angle about
    /// its axis plus the whole turns that bring it closest.
    private static func continuousRotationVector(_ rotation: simd_quatd, near reference: SIMD3<Double>) -> SIMD3<Double> {
        let q = rotation.real < 0 ? simd_quatd(vector: -rotation.vector) : rotation
        let sine = simd_length(q.imag)
        let axis: SIMD3<Double>
        let angle: Double
        if sine > 1e-12 {
            axis = q.imag / sine
            angle = 2 * atan2(sine, q.real)
        } else {
            // No axis of its own: a whole number of turns about the predicted one.
            let length = simd_length(reference)
            guard length > 1e-12 else { return 2 * q.imag }
            axis = reference / length
            angle = 0
        }
        let turn = 2 * Double.pi
        let turns = ((simd_dot(axis, reference) - angle) / turn).rounded()
        return axis * (angle + turns * turn)
    }

    /// The rotation of rotation vector `vector`.
    private static func exponential(_ vector: SIMD3<Double>) -> simd_quatd {
        let angle = simd_length(vector)
        guard angle > 1e-12 else { return simd_quatd(vector: SIMD4(vector / 2, 1)) }
        return simd_quatd(angle: angle, axis: vector / angle)
    }

    /// At most `rate` samples a second (the last one always kept): a 1 kHz
    /// IMU says nothing a frame needs that 100 Hz does not.
    func decimated(maximumRate rate: Double) -> SphericalMotionTrack {
        guard rate.isFinite, rate > 0 else { return self }
        let spacing = 1 / rate
        var kept: [Sample] = [samples[0]]
        for sample in samples.dropFirst().dropLast() where sample.time - kept[kept.count - 1].time >= spacing {
            kept.append(sample)
        }
        kept.append(samples[samples.count - 1])
        return SphericalMotionTrack(samples: kept, worldDown: worldDown, isTruncated: isTruncated) ?? self
    }

    private static func gain(_ dt: Double, _ timeConstant: Double) -> Double {
        guard dt.isFinite, dt > 0 else { return 1 }
        return 1 - exp(-dt / timeConstant)
    }
}
