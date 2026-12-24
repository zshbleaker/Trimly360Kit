//
//  Insta360Stub.swift
//  Trimly360KitTests
//
//  Synthetic Insta360 files for the trailer tests: protobuf metadata, the
//  records of a trailer and its fixed tail, walked (X3) or indexed (X4 / X5).
//  The calibration strings are those of a real X3, as raw360-formats publishes
//  them; the serial numbers are made up. Ported from raw360-formats
//  `test/fixtures/insta360.stub.dart` (MIT, see THIRD_PARTY_NOTICES.md).
//

import Foundation

nonisolated enum Insta360Stub {
    static let x3Serial = "IAQZZ00000TEST"
    static let x3Model = "Insta360 X3"
    static let x3Firmware = "v1.0.93_build1"

    static let x3OffsetV1 =
        "2_2905.880_2960.630_3009.220_0.171_0.125_89.532_2897.780_8937.430_3000.010_-0.013_-0.020_89.463_11904_5952_2887"

    static let x3OffsetV3 =
        "2_1.948170_4627.540_4627.460_2967.480_2999.850_-0.029_-0.038_89.510_0.000000_0.000000_0.000000_0.38808271_"
        + "1.29547262_-3.96876335_0.00178320_-0.00158561_11904_5952_71_1.948170_4615.530_4615.530_8933.200_2998.620_-0.030_"
        + "-0.086_89.487_-0.000275_0.000160_-0.026903_0.39306432_1.25673521_-3.90715361_-0.00147705_0.00090004_11904_5952_71_"
        + "199424"

    /// The accelerometer of the MakerNote of the same X3 photo, in g.
    static let x3Accelerometer = SIMD3<Double>(-1.003906, -0.124023, 0.082031)

    static let x5Model = "Insta360 X5"
    static let x5GroupIdentity = "VID_20250501_101010_004"

    /// The radial terms past k3 of `x5OffsetV6`.
    static let x5K4 = 0.01
    static let x5K5 = -0.002

    /// A V6 string made of the lens values of `x3OffsetV3`, with k4 / k5 as
    /// above, p3, p4 and the thin prism terms at 0, and the packed word
    /// 394240 (6 << 16 | 0x0400).
    static let x5OffsetV6: String = {
        let v3 = x3OffsetV3.split(separator: "_").map(String.init)
        func lens(_ index: Int) -> String {
            let t = Array(v3[(1 + index * 19)..<(1 + (index + 1) * 19)])
            // xi fx fy cx cy yaw pitch roll tx ty tz k1 k2 k3, k4 k5, p1 p2, p3 p4 s1 s2 s3 s4, w h type
            return (t[0..<14] + ["\(x5K4)", "\(x5K5)"] + t[14..<16] + ["0", "0", "0", "0", "0", "0"] + t[16...]).joined(separator: "_")
        }
        return "2_\(lens(0))_\(lens(1))_394240"
    }()

    // MARK: - Little-endian and protobuf encoding

    static func u16le(_ value: Int) -> [UInt8] { [UInt8(value & 0xFF), UInt8((value >> 8) & 0xFF)] }

    static func u32le(_ value: Int) -> [UInt8] {
        let v = UInt32(truncatingIfNeeded: value)
        return [UInt8(v & 0xFF), UInt8((v >> 8) & 0xFF), UInt8((v >> 16) & 0xFF), UInt8(v >> 24)]
    }

    static func u64le(_ value: Int) -> [UInt8] {
        let v = UInt64(truncatingIfNeeded: value)
        return (0..<8).map { UInt8((v >> (8 * UInt64($0))) & 0xFF) }
    }

    static func f32le(_ value: Double) -> [UInt8] {
        withUnsafeBytes(of: Float(value).bitPattern.littleEndian) { Array($0) }
    }

    static func f64le(_ value: Double) -> [UInt8] {
        withUnsafeBytes(of: value.bitPattern.littleEndian) { Array($0) }
    }

    static func pbVarint(_ value: Int) -> [UInt8] {
        var bytes: [UInt8] = []
        var rest = UInt64(bitPattern: Int64(value))
        for _ in 0..<10 {
            let byte = UInt8(rest & 0x7F)
            rest >>= 7
            if rest == 0 { bytes.append(byte); return bytes }
            bytes.append(byte | 0x80)
        }
        return bytes
    }

    static func pbKey(_ field: Int, _ wireType: Int) -> [UInt8] { pbVarint(field << 3 | wireType) }
    static func pbVarintField(_ field: Int, _ value: Int) -> [UInt8] { pbKey(field, 0) + pbVarint(value) }
    static func pbBytesField(_ field: Int, _ bytes: [UInt8]) -> [UInt8] { pbKey(field, 2) + pbVarint(bytes.count) + bytes }
    static func pbStringField(_ field: Int, _ value: String) -> [UInt8] { pbBytesField(field, Array(value.utf8)) }
    static func pbFloatField(_ field: Int, _ value: Double) -> [UInt8] { pbKey(field, 5) + f32le(value) }
    static func pbDoubleField(_ field: Int, _ value: Double) -> [UInt8] { pbKey(field, 1) + f64le(value) }

    // MARK: - Metadata records

    /// The metadata record of an X3 photo, with fields the reader skips around
    /// the ones it reads. `floatRanges` writes the IMU ranges as floats, as the
    /// schema has them, rather than as the varints of the X3.
    static func x3Metadata(
        offsetV1: String? = x3OffsetV1,
        offsetV3: String? = x3OffsetV3,
        rawGyro: Bool? = true,
        withRanges: Bool = true,
        floatRanges: Bool = false
    ) -> [UInt8] {
        var bytes: [UInt8] = []
        bytes += pbStringField(1, x3Serial)
        bytes += pbStringField(2, x3Model)
        bytes += pbStringField(3, x3Firmware)
        if let offsetV1 { bytes += pbStringField(5, offsetV1) }
        // Skipped: the offset of the trailer, a negative varint, a double
        bytes += pbVarintField(9, 21_971_125)
        bytes += pbVarintField(10, -1)
        if offsetV1 != nil { bytes += pbStringField(17, "2_1_1_1_0_0_0_1_1_1_0_0_0_2_1_0") }
        bytes += pbBytesField(19, pbVarintField(1, 11968) + pbVarintField(2, 5984))
        bytes += pbDoubleField(25, 4.576444625854492)
        bytes += pbBytesField(27, pbVarintField(1, 5952) + pbVarintField(2, 5952) + pbVarintField(3, 5984) + pbVarintField(4, 5984))
        if let offsetV3 { bytes += pbStringField(54, offsetV3) }
        // Skipped: the rotation of the photo, nine floats
        for value in [-0.9976, 0.0549, 0.0415, -0.0578, -0.9958, -0.0716, 0.0373, -0.0738, 0.9966] {
            bytes += pbFloatField(60, value)
        }
        if let rawGyro { bytes += pbVarintField(62, rawGyro ? 1 : 0) }
        if withRanges {
            bytes += pbBytesField(65, floatRanges
                ? pbFloatField(1, 16) + pbFloatField(2, 1000)
                : pbVarintField(1, 32) + pbVarintField(2, 2000))
        }
        bytes += pbVarintField(68, 0)
        return bytes
    }

    /// The metadata record of an X5 video (synthetic, with the values of
    /// fields 79, 80, 129 and 131 that real X5 files carry). A nil field is
    /// left out. `crop` writes field 27 as the X5 does (5376 → 5312).
    static func x5Metadata(
        offsetV6: String? = nil,
        fileLayout: Int? = 2,
        trackOrder: Int? = 1,
        imageCategory: Int? = 2,
        streamLayout: Int? = 4,
        groupIdentity: String? = x5GroupIdentity,
        groupIndex: Int = 0,
        crop: Bool = false
    ) -> [UInt8] {
        var bytes: [UInt8] = []
        bytes += pbStringField(1, "IAXFB2501ABCDE")
        bytes += pbStringField(2, x5Model)
        bytes += pbStringField(3, "v1.2.3_build1")
        if let groupIdentity {
            bytes += pbBytesField(26, pbVarintField(1, 1) + pbVarintField(2, groupIndex) + pbStringField(3, groupIdentity) + pbVarintField(4, 2))
        }
        if crop {
            bytes += pbBytesField(27, pbVarintField(1, 5376) + pbVarintField(2, 5376) + pbVarintField(3, 5312) + pbVarintField(4, 5312))
        }
        if let fileLayout { bytes += pbVarintField(79, fileLayout) }
        if let trackOrder { bytes += pbVarintField(80, trackOrder) }
        bytes += pbStringField(111, offsetV6 ?? x5OffsetV6)
        if let imageCategory { bytes += pbVarintField(129, imageCategory) }
        if let streamLayout { bytes += pbVarintField(131, streamLayout) }
        return bytes
    }

    // MARK: - Trailer

    /// A record of a trailer: its payload, then its footer (format, id, length).
    static func record(_ id: Int, _ payload: [UInt8], format: Int = 0) -> [UInt8] {
        payload + [UInt8(format), UInt8(id)] + u32le(payload.count)
    }

    /// The bytes of a JPEG of no consequence: start and end of the image.
    static let jpegStub: [UInt8] = [0xFF, 0xD8, 0xFF, 0xD9]

    static let magic = "8db42d694ccc418790edff439fe026bf"

    /// A file of `body` followed by a trailer of `records`, in file order (the
    /// last one ends next to the tail).
    static func file(
        _ records: [[UInt8]],
        body: [UInt8] = jpegStub,
        version: Int = 3,
        magic: String = magic,
        trailerLength: Int? = nil
    ) -> Data {
        let payload = records.flatMap { $0 }
        return Data(body + payload + MP4Fixture.zeros(32) + u32le(trailerLength ?? payload.count + 72) + u32le(version) + Array(magic.utf8))
    }

    static func tail(_ trailerLength: Int) -> [UInt8] {
        MP4Fixture.zeros(32) + u32le(trailerLength) + u32le(3) + Array(magic.utf8)
    }

    /// The 98-byte indexed trailer of insta360-rs ("Minimal indexed-tail
    /// example"), in its inst box: a metadata record whose field 2 names an
    /// "X5", its footer, a directory of one entry and the directory's footer,
    /// then the tail.
    static let minimalIndexedTail: [UInt8] =
        [0x00, 0x00, 0x00, 0x6A] + Array("inst".utf8)
        + [0x12, 0x02, 0x58, 0x35]
        + [0x01, 0x01, 0x04, 0x00, 0x00, 0x00]
        + [0x01, 0x01, 0x04, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00]
        + [0x00, 0x00, 0x0A, 0x00, 0x00, 0x00]
        + tail(98)

    /// An indexed trailer, as the X4 and later write it, in its inst box: the
    /// metadata record (protobuf), the IMU record when given, each starting at
    /// a multiple of `padTo` bytes (zeros between them), then the directory of
    /// their places and its footer, then the tail.
    static func indexedTail(
        metadata: [UInt8],
        imu: [UInt8]? = nil,
        padTo: Int = 0,
        zeroEntry: Bool = false,
        directoryLength: Int? = nil,
        badMetadataFooter: Bool = false,
        extraRecords: [(id: Int, payload: [UInt8])] = []
    ) -> [UInt8] {
        var payload: [UInt8] = []
        var entries: [UInt8] = zeroEntry ? MP4Fixture.zeros(10) : []
        func add(_ id: Int, _ format: Int, _ record: [UInt8], badFooter: Bool = false) {
            if padTo > 0, payload.count % padTo != 0 {
                payload += MP4Fixture.zeros(padTo - payload.count % padTo)
            }
            let entry: [UInt8] = [UInt8(id), UInt8(format)]
            entries += entry
            entries += u32le(record.count)
            entries += u32le(payload.count)
            let footer: [UInt8] = [UInt8(format), UInt8(badFooter ? 7 : id)]
            payload += record
            payload += footer
            payload += u32le(record.count)
        }
        add(1, 1, metadata, badFooter: badMetadataFooter)
        if let imu { add(3, 0, imu) }
        for record in extraRecords { add(record.id, 0, record.payload) }
        var records: [UInt8] = payload
        records += entries
        records += [0, 0]
        records += u32le(directoryLength ?? entries.count)
        let trailerLength = records.count + 72
        var result: [UInt8] = MP4Fixture.uint32(trailerLength + 8)
        result += Array("inst".utf8)
        result += records
        result += tail(trailerLength)
        return result
    }

    /// Raw IMU samples (20 bytes each) with the given raw accelerometer values
    /// and a still gyroscope.
    static func rawImuSamples(_ accelerometer: [(Int, Int, Int)]) -> [UInt8] {
        var bytes: [UInt8] = []
        for (index, a) in accelerometer.enumerated() {
            bytes += u64le(1000 * index)
            bytes += u16le(a.0)
            bytes += u16le(a.1)
            bytes += u16le(a.2)
            for _ in 0..<3 { bytes += u16le(32768) }
        }
        return bytes
    }

    /// IMU samples of doubles (56 bytes each) with the given accelerometer
    /// values in g and a still gyroscope.
    static func imuSamples(_ accelerometer: [(Double, Double, Double)]) -> [UInt8] {
        var bytes: [UInt8] = []
        for (index, a) in accelerometer.enumerated() {
            bytes += u64le(index)
            bytes += f64le(a.0)
            bytes += f64le(a.1)
            bytes += f64le(a.2)
            for _ in 0..<3 { bytes += f64le(0) }
        }
        return bytes
    }

    // MARK: - Whole videos

    /// An X5 two-track video: an MP4 of two 3840 × 3840 HEVC tracks and the
    /// sound, then an indexed trailer in its inst box.
    static func x5Video(metadata: [UInt8]? = nil, trailer: Bool = true, side: Int = 3840) -> Data {
        let moov = MP4Fixture.moov([
            MP4Fixture.videoTrack([], width: side, height: side, trackID: 1, handlerType: "vide", handlerName: "INS.HVC"),
            MP4Fixture.videoTrack([], width: side, height: side, trackID: 2, handlerType: "vide", handlerName: "INS.HVC"),
            MP4Fixture.audioTrack(trackID: 3, handlerType: "soun"),
        ])
        let tail = trailer ? indexedTail(metadata: metadata ?? x5Metadata(crop: true), padTo: 4096) : []
        return MP4Fixture.file(moov, moovAtEnd: true, trailing: tail)
    }

    /// An X3 side-by-side video: one 5760 × 2880 track, then a walked trailer.
    static func x3Video(metadata: [UInt8]? = nil, trailer: Bool = true) -> Data {
        let moov = MP4Fixture.moov([
            MP4Fixture.videoTrack([], width: 5760, height: 2880, trackID: 1, handlerType: "vide", handlerName: "INS.HVC"),
            MP4Fixture.audioTrack(trackID: 2, handlerType: "soun"),
        ])
        let base = MP4Fixture.file(moov, moovAtEnd: true)
        guard trailer else { return base }
        // A tilted camera, so that the levelling shows: gravity off the body x axis
        let records = record(3, rawImuSamples([(32768 - 1000, 32768 - 100, 32768 + 300)])) + record(1, metadata ?? x3Metadata(), format: 1)
        return base + Data(records + tail(records.count + 72))
    }
}
