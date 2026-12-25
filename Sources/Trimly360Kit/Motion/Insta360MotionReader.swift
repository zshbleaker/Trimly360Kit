//
//  Insta360MotionReader.swift
//  Trimly360Kit
//
//  The attitude of an Insta360 recording, from the IMU record of its trailer
//  (`Insta360TrailerReader.motionRecords`), put on the video's clock by the
//  time of its first frame (metadata field 24, else the first entry of the
//  record of the frames' times — `origin`), and fused (`AttitudeFusion`) in
//  the body frame `Leveling` levels.
//
//  The samples are 20 bytes raw (a u64 time, then the accelerometer and the
//  gyroscope as u16 around 32768, scaled by the ranges of metadata field 65)
//  when metadata field 62 says so, else 56 bytes (a u64 time and six f64s:
//  the accelerometer in g, the gyroscope in radians a second, as
//  telemetry-parser reads them — not verified on a real file). Measured on an
//  X5: raw samples at 1 kHz, times in microseconds, the first one 2.8 ms after
//  the first frame time's; ranges 32 g and 2000 °/s; the gyroscope's axes are the accelerometer's — integrated
//  with this sign, it predicts the accelerometer's tilt over the recording
//  within 2.6° on average (the opposite sign: 23°; 1000 or 4000 °/s: 3.7° and
//  15°). Gravity cannot tell a clock that is off; image motion can: measured
//  on an X5 at 59.94 fps, the shift of the picture at a
//  lens centre between frames agrees with the gyroscope best (R² 0.4–0.95)
//  on field 24's clock, within 1–3 ms, and poorly on the first frame time's
//  (R² 0.14–0.33, 83–117 ms off) — so far off that a picture stabilized by it
//  shakes as much as the camera.
//
//  Pure logic: Foundation and simd only.
//

@_spi(Trimly360Kit) import TrimlyMediaKit
import Foundation
import simd

nonisolated enum Insta360MotionReader {
    /// Most bytes of the IMU record read: 256 MiB, about 3.7 hours of raw 1 kHz
    /// samples (1.3 hours of the 56-byte kind). The record is fused from
    /// chunks (`chunkSamples`), so this bounds the time a read can take, not
    /// the memory. A longer record gives a track that says it ends early
    /// (`SphericalMotionTrack.isTruncated`).
    static let maxImuBytes = 256 * 1024 * 1024
    /// Samples read at a time: 1.25 MiB of raw samples, 3.5 MiB of the others.
    static let chunkSamples = 64 * 1024
    /// Attitudes kept a second.
    static let outputRate = 100.0

    private static let rawSampleLength = 20
    private static let sampleLength = 56
    private static let rawZero = 32768.0
    private static let frameTimeLength = 16

    /// The samples of the IMU record, a chunk of them in memory at a time.
    /// The fusion reads them in order, except that it reads the first seconds
    /// twice (the gravity estimate, then the integration), which the one
    /// chunk it holds covers; anything else out of order reads a chunk again.
    private final class SampleWindow {
        struct ShortRead: Error {}

        private let source: MediaByteSource
        private let start: Int64
        let length: Int
        let count: Int
        private let chunkSamples: Int
        private var firstIndex = 0
        private var bytes: [UInt8] = []

        init(source: MediaByteSource, start: Int64, length: Int, count: Int, chunkSamples: Int) {
            self.source = source
            self.start = start
            self.length = length
            self.count = count
            self.chunkSamples = max(1, chunkSamples)
        }

        /// The chunk holding sample `index`, and where the sample starts in it.
        func locate(_ index: Int) throws -> (bytes: [UInt8], offset: Int) {
            let chunkStart = index / chunkSamples * chunkSamples
            if chunkStart != firstIndex || bytes.isEmpty {
                let samples = min(chunkSamples, count - chunkStart)
                let data = try source.read(at: start + Int64(chunkStart * length), count: samples * length)
                guard data.count == samples * length else { throw ShortRead() }
                bytes = [UInt8](data)
                firstIndex = chunkStart
            }
            return (bytes, (index - firstIndex) * length)
        }

        /// The time stamp of sample `index`, in the record's ticks.
        func stamp(_ index: Int) throws -> UInt64 {
            let (bytes, offset) = try locate(index)
            return u64le(bytes, offset)
        }
    }

    /// The attitude of the recording `source` holds. `maxImuBytes` and
    /// `chunkSamples` are the limits above; the arguments are for tests.
    static func read(
        _ source: MediaByteSource,
        maxImuBytes: Int = Insta360MotionReader.maxImuBytes,
        chunkSamples: Int = Insta360MotionReader.chunkSamples
    ) throws -> SphericalMotionTrack? {
        guard let records = try Insta360TrailerReader.motionRecords(source) else { return nil }
        let length = records.isRawGyro ? rawSampleLength : sampleLength
        let total = records.imuLength / length
        let count = min(total, maxImuBytes / length)
        guard count >= 2 else { return nil }
        let window = SampleWindow(
            source: source, start: records.imuStart, length: length, count: count, chunkSamples: chunkSamples
        )

        var frames: ClosedRange<UInt64>?
        if let start = records.frameTimesStart, records.frameTimesLength >= frameTimeLength {
            let first = [UInt8](try source.read(at: start, count: 8))
            let lastOffset = start + Int64((records.frameTimesLength / frameTimeLength - 1) * frameTimeLength)
            let last = [UInt8](try source.read(at: lastOffset, count: 8))
            if first.count == 8, last.count == 8, u64le(first, 0) <= u64le(last, 0) {
                frames = u64le(first, 0)...u64le(last, 0)
            }
        }
        do {
            let firstStamp = try window.stamp(0)
            let unit = secondsPerTick(try (0..<min(count, 2001)).map(window.stamp))
            let zero = origin(firstFrame: records.firstFrameTime, frames: frames) ?? firstStamp
            func time(_ stamp: UInt64) -> Double {
                stamp >= zero ? Double(stamp - zero) * unit : -Double(zero - stamp) * unit
            }

            let accelerometerScale = (records.accelerometerRange ?? 1) / rawZero
            let gyroscopeScale = (records.gyroscopeRange ?? 2000) / rawZero * .pi / 180
            let track = try AttitudeFusion.track(count: count, outputRate: outputRate) { index in
                let (bytes, offset) = try window.locate(index)
                let at = offset + 8
                let accelerometer: Vec3, gyroscope: Vec3
                if records.isRawGyro {
                    accelerometer = Vec3(raw(bytes, at), raw(bytes, at + 2), raw(bytes, at + 4)) * accelerometerScale
                    gyroscope = Vec3(raw(bytes, at + 6), raw(bytes, at + 8), raw(bytes, at + 10)) * gyroscopeScale
                } else {
                    accelerometer = Vec3(f64le(bytes, at), f64le(bytes, at + 8), f64le(bytes, at + 16))
                    gyroscope = Vec3(f64le(bytes, at + 24), f64le(bytes, at + 32), f64le(bytes, at + 40))
                }
                return (time(u64le(bytes, offset)), body(accelerometer), body(gyroscope))
            }
            guard let track, total > count else { return track }
            // The record goes on past what was read: the track says so.
            return SphericalMotionTrack(samples: track.samples, worldDown: track.worldDown, isTruncated: true)
        } catch is SampleWindow.ShortRead {
            // The file ends before its trailer says the record does.
            return nil
        }
    }

    /// The time of the video's first frame on the IMU's clock: metadata field
    /// 24 when the frames' times bracket it — the record of those times can
    /// begin several frames before the video does (measured on an X5 at
    /// 59.94 fps: 5–7 entries, a gyroscope 83–117 ms early on its first stamp) — else that
    /// record's first stamp; nil without the record.
    static func origin(firstFrame: UInt64?, frames: ClosedRange<UInt64>?) -> UInt64? {
        guard let frames else { return nil }
        guard let firstFrame, frames.contains(firstFrame) else { return frames.lowerBound }
        return firstFrame
    }

    /// The IMU's axes in the body frame (`Leveling.downBodyFromAccelerometer`):
    /// body x = IMU x, body y = IMU z, body z = −IMU y — a proper rotation, so
    /// angular rates turn the same way vectors do.
    static func body(_ imu: Vec3) -> Vec3 { Vec3(imu.x, imu.z, -imu.y) }

    /// Microseconds when the samples are microseconds apart (a 20 kHz IMU or
    /// slower), else milliseconds.
    static func secondsPerTick(_ stamps: [UInt64]) -> Double {
        var steps: [UInt64] = []
        for index in 1..<min(stamps.count, 2001) where stamps[index] > stamps[index - 1] {
            steps.append(stamps[index] - stamps[index - 1])
        }
        guard !steps.isEmpty else { return 1e-6 }
        return steps.sorted()[steps.count / 2] > 50 ? 1e-6 : 1e-3
    }

    private static func raw(_ bytes: [UInt8], _ offset: Int) -> Double {
        Double(Int(bytes[offset]) | Int(bytes[offset + 1]) << 8) - rawZero
    }

    private static func u64le(_ bytes: [UInt8], _ offset: Int) -> UInt64 {
        var value: UInt64 = 0
        for i in 0..<8 { value |= UInt64(bytes[offset + i]) << (8 * UInt64(i)) }
        return value
    }

    private static func f64le(_ bytes: [UInt8], _ offset: Int) -> Double {
        Double(bitPattern: u64le(bytes, offset))
    }
}
