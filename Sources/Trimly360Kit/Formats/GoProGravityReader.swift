//
//  GoProGravityReader.swift
//  Trimly360Kit
//
//  GoPro GPMF GRAV telemetry: the probe's first levelling of a recording (one
//  packet), and the per-packet decoding `GoProMotionReader` shares when it
//  reads the whole gravity timeline with the attitude in one pass. Pure, bounded reads
//  through the same byte source as the other probes.
//  Format: https://github.com/gopro/gpmf-parser/blob/main/docs/README.md
//
@_spi(Trimly360Kit) import TrimlyMediaKit
import Foundation

nonisolated enum GoProGravityReader {
    /// Packets the probe tries for a usable sample: the first is the one in practice.
    private static let maxStartPackets = 4
    private static let maxPacketBytes = 256 * 1024

    /// Gravity at the start of the recording in the face-table frame: the
    /// first usable sample of the first packet that has one (a second of
    /// telemetry), read from the head of the track's tables. What the layout levels by
    /// (`GoProEACGeometry.startDown`), equal to the full timeline's value at
    /// time zero. Nil without a readable GRAV sample in its first packets.
    static func startDown(_ source: any MediaByteSource) throws -> Vec3? {
        let packets: [MP4SampleTable.Sample]
        do {
            packets = try MP4SampleTable.firstSamples(source, entry: "gpmd", count: maxStartPackets)
        } catch is MP4ReadError {
            // The lens layout is known from the video tracks. Initial levelling
            // is optional here; the full motion read reports the failure.
            return nil
        }
        for packet in packets {
            guard MP4SampleTable.fits(packet, length: source.length, maximumSize: maxPacketBytes) else { continue }
            let bytes = [UInt8](try source.read(at: Int64(packet.offset), count: packet.size))
            let range = 0..<bytes.count
            let samples = samples(
                of: packet,
                gravity: values(bytes, key: "GRAV", components: 3, range: range, depth: 0),
                orientations: values(bytes, key: "IORI", components: 4, range: range, depth: 0)
            )
            // The first usable sample, normalized once more: what the gravity
            // timeline holds for it (`GoProGravityTimeline`), so the first
            // frame levels bit for bit as the read telemetry does.
            if let first = samples.first(where: { $0.time.isFinite }),
               let down = SphericalMath.normalized(first.down) { return down }
        }
        return nil
    }

    /// The gravity samples of one packet on the source clock, each in its
    /// slot (`packet.time` + its share of `packet.duration`), the invalid
    /// ones left out without shifting the others. `gravity` and
    /// `orientations` are the packet's GRAV and IORI (`values`).
    static func samples(
        of packet: MP4SampleTable.Sample, gravity: [[Double]?], orientations: [[Double]?]
    ) -> [(time: Double, down: Vec3)] {
        let downs = vectors(gravity: gravity, orientations: orientations)
        return downs.enumerated().compactMap { index, down in
            down.map { (time: packet.time + packet.duration * Double(index) / Double(downs.count), down: $0) }
        }
    }

    /// GRAV is in the camera body, IORI turns body gravity into the encoded
    /// image's frame. Apply it before mapping (x, y, z) to EAC (x, -y, z).
    /// These are not raw ACCL/GYRO's ORIN/ORIO axes. See GoPro's explanation:
    /// https://github.com/gopro/gpmf-parser/issues/170
    static func vectors(_ b: [UInt8], range: Range<Int>, depth: Int) -> [Vec3?] {
        vectors(
            gravity: values(b, key: "GRAV", components: 3, range: range, depth: depth),
            orientations: values(b, key: "IORI", components: 4, range: range, depth: depth)
        )
    }

    /// `vectors` over a packet's GRAV and IORI values already parsed.
    static func vectors(gravity: [[Double]?], orientations: [[Double]?]) -> [Vec3?] {
        gravity.enumerated().map { index, value in
            guard let value else { return nil }
            var raw = Vec3(value[0], value[1], value[2])
            let norm = (raw * raw).sum()
            guard norm.isFinite, (0.25...2.25).contains(norm) else { return nil }
            if orientations.count == gravity.count, let q = orientations[index],
               let rotation = Mat3.quaternion(w: q[0], x: q[1], y: q[2], z: q[3]) {
                raw = rotation.apply(raw)
            }
            return SphericalMath.normalized(Vec3(raw.x, -raw.y, raw.z))
        }
    }

    /// Preserve invalid samples' slots so they never shift the source clock.
    /// Search the whole packet for each stream: IORI can follow GRAV.
    static func values(_ b: [UInt8], key target: String, components: Int, range: Range<Int>, depth: Int) -> [[Double]?] {
        guard depth < 8, range.lowerBound >= 0, range.upperBound <= b.count else { return [] }
        var offset = range.lowerBound
        var scales = [1.0]
        while offset + 8 <= range.upperBound {
            let key = MP4Bytes.fourCC(b, offset)
            let type = b[offset + 4], size = Int(b[offset + 5])
            let count = Int(b[offset + 6]) << 8 | Int(b[offset + 7])
            let start = offset + 8, length = size * count
            guard start + length <= range.upperBound else { return [] }
            if type == 0 {
                let nested = values(b, key: target, components: components, range: start..<(start + length), depth: depth + 1)
                if !nested.isEmpty { return nested }
            } else if key == "SCAL" {
                let width = numericWidth(type)
                if width > 0, length >= width, length % width == 0 {
                    scales = Swift.stride(from: start, to: start + length, by: width).map { number(b, $0, type) }
                }
            } else if key == target {
                let width = numericWidth(type)
                guard width > 0, size == components * width, count > 0 else { return [] }
                let divisor = (0..<components).map { scales[min($0, scales.count - 1)] }
                guard divisor.allSatisfy({ $0.isFinite && $0 > 0 }) else { return [] }
                return (0..<count).map { index in
                    let at = start + index * size
                    let value = (0..<components).map { number(b, at + $0 * width, type) / divisor[$0] }
                    return value.allSatisfy(\.isFinite) ? value : nil
                }
            }
            offset = start + (length + 3) / 4 * 4
        }
        return []
    }

    private static func numericWidth(_ type: UInt8) -> Int {
        switch type {
        case 115, 83: 2 // s, S
        case 108, 76, 102: 4 // l, L, f
        case 100: 8 // d
        default: 0
        }
    }

    private static func number(_ b: [UInt8], _ at: Int, _ type: UInt8) -> Double {
        switch type {
        case 115: Double(Int16(bitPattern: UInt16(b[at]) << 8 | UInt16(b[at + 1])))
        case 83: Double(UInt16(b[at]) << 8 | UInt16(b[at + 1]))
        case 108: Double(Int32(bitPattern: MP4Bytes.u32(b, at)))
        case 76: Double(MP4Bytes.u32(b, at))
        case 102: Double(Float(bitPattern: MP4Bytes.u32(b, at)))
        case 100: Double(bitPattern: MP4Bytes.u64(b, at))
        default: .nan
        }
    }
}
