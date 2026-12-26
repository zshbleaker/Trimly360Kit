import Foundation
import simd

public extension SphericalMotionData {
    /// Lossless, versioned telemetry for a host-managed cache.
    func encoded() -> Data { SphericalMotionArchive.encode(self) }

    /// Returns nil for incomplete or unsupported telemetry.
    init?(encoded bytes: Data) {
        guard let data = SphericalMotionArchive.decode(bytes) else { return nil }
        self.init(track: data.track, gravity: data.gravity)
    }
}

/// The bytes a `SphericalMotionData` is kept as: every number by its bit
/// pattern, so the value read back is equal to the one read — its digest too.
///
/// Layout (little-endian): "TSMA", UInt16 version, UInt8 flags (1 attitude,
/// 2 attitude truncated, 4 gravity, 8 gravity truncated), UInt8 reserved;
/// with an attitude, world-down (3 × Float64) and a UInt64 count of samples
/// (time, x, y, z, w); with gravity, a UInt64 count of samples (time, x, y, z).
private nonisolated enum SphericalMotionArchive {
    private static let magic: [UInt8] = Array("TSMA".utf8)
    private static let version: UInt16 = 1

    private enum Flag {
        static let track: UInt8 = 1
        static let trackTruncated: UInt8 = 2
        static let gravity: UInt8 = 4
        static let gravityTruncated: UInt8 = 8
    }

    static func encode(_ data: SphericalMotionData) -> Data {
        var flags: UInt8 = 0
        if let track = data.track {
            flags |= Flag.track
            if track.isTruncated { flags |= Flag.trackTruncated }
        }
        if let gravity = data.gravity {
            flags |= Flag.gravity
            if gravity.isTruncated { flags |= Flag.gravityTruncated }
        }
        var out = Data(magic)
        out.reserveCapacity(
            8 + 32 + 40 * (data.track?.samples.count ?? 0) + 8 + 32 * (data.gravity?.samples.count ?? 0)
        )
        append(version, to: &out)
        out.append(contentsOf: [flags, 0])
        if let track = data.track {
            for value in [track.worldDown.x, track.worldDown.y, track.worldDown.z] { append(value, to: &out) }
            append(UInt64(track.samples.count), to: &out)
            for sample in track.samples {
                let q = sample.attitude.vector
                for value in [sample.time, q.x, q.y, q.z, q.w] { append(value, to: &out) }
            }
        }
        if let gravity = data.gravity {
            append(UInt64(gravity.samples.count), to: &out)
            for sample in gravity.samples {
                for value in [sample.time, sample.down.x, sample.down.y, sample.down.z] { append(value, to: &out) }
            }
        }
        return out
    }

    /// The telemetry in `bytes`, or nil when they are not a whole archive of
    /// this version holding a usable value.
    static func decode(_ bytes: Data) -> (track: SphericalMotionTrack?, gravity: GoProGravityTimeline?)? {
        var reader = Reader(bytes: bytes)
        guard reader.bytes(4) == magic, reader.uint16() == version,
              let flags = reader.bytes(2)?.first else { return nil }
        var track: SphericalMotionTrack?
        if flags & Flag.track != 0 {
            guard let x = reader.double(), let y = reader.double(), let z = reader.double(),
                  let count = reader.count(stride: 40) else { return nil }
            var samples: [SphericalMotionTrack.Sample] = []
            samples.reserveCapacity(count)
            for _ in 0..<count {
                guard let time = reader.double(), let qx = reader.double(), let qy = reader.double(),
                      let qz = reader.double(), let qw = reader.double() else { return nil }
                samples.append(.init(time: time, attitude: simd_quatd(vector: SIMD4(qx, qy, qz, qw))))
            }
            guard let cleaned = SphericalMotionTrack(
                cleanSamples: samples, worldDown: Vec3(x, y, z), isTruncated: flags & Flag.trackTruncated != 0
            ) else { return nil }
            track = cleaned
        }
        var gravity: GoProGravityTimeline?
        if flags & Flag.gravity != 0 {
            guard let count = reader.count(stride: 32) else { return nil }
            var samples: [GoProGravityTimeline.Sample] = []
            samples.reserveCapacity(count)
            for _ in 0..<count {
                guard let time = reader.double(), let x = reader.double(), let y = reader.double(),
                      let z = reader.double() else { return nil }
                samples.append(.init(time: time, down: Vec3(x, y, z)))
            }
            guard let cleaned = GoProGravityTimeline(
                cleanSamples: samples, isTruncated: flags & Flag.gravityTruncated != 0
            ) else { return nil }
            gravity = cleaned
        }
        guard reader.isAtEnd, track != nil || gravity != nil else { return nil }
        return (track, gravity)
    }

    private static func append<T: FixedWidthInteger>(_ value: T, to data: inout Data) {
        withUnsafeBytes(of: value.littleEndian) { data.append(contentsOf: $0) }
    }

    private static func append(_ value: Double, to data: inout Data) {
        append(value.bitPattern, to: &data)
    }

    private struct Reader {
        let bytes: Data
        var offset: Int

        init(bytes: Data) {
            self.bytes = bytes
            offset = bytes.startIndex
        }

        var isAtEnd: Bool { offset == bytes.endIndex }

        mutating func bytes(_ count: Int) -> [UInt8]? {
            guard count >= 0, bytes.endIndex - offset >= count else { return nil }
            defer { offset += count }
            return Array(bytes[offset..<(offset + count)])
        }

        mutating func integer<T: FixedWidthInteger>(_: T.Type) -> T? {
            let size = MemoryLayout<T>.size
            guard bytes.endIndex - offset >= size else { return nil }
            defer { offset += size }
            var value: T = 0
            _ = withUnsafeMutableBytes(of: &value) { bytes.copyBytes(to: $0, from: offset..<(offset + size)) }
            return T(littleEndian: value)
        }

        mutating func uint16() -> UInt16? { integer(UInt16.self) }

        mutating func double() -> Double? { integer(UInt64.self).map(Double.init(bitPattern:)) }

        /// A sample count whose samples (`stride` bytes each) fit in what is left.
        mutating func count(stride: Int) -> Int? {
            guard let value = integer(UInt64.self), value <= UInt64((bytes.endIndex - offset) / stride) else { return nil }
            return Int(value)
        }
    }
}
