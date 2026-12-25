//
//  Insta360TrailerTests.swift
//  Trimly360KitTests
//
//  The trailer Insta360 cameras append to their files: both addressings
//  (walked on the X3, indexed from the X4 on), the metadata fields, the IMU
//  mean, the read budget (the tail chunk plus the two IMU reads, nothing of
//  the thumbnail), the three calibration strings and the track order.
//  Ported from raw360-formats `test/insta360_trailer_test.dart`.
//

import TrimlyMediaKitTestSupport
@_spi(Trimly360Kit) import TrimlyMediaKit
import Foundation
import Testing
@testable import Trimly360Kit

@Suite("Insta360 trailer")
struct Insta360TrailerTests {
    typealias S = Insta360Stub

    // Raw accelerometer values of 32 g full scale (1024 per g) around the X3 photo's gravity: -1028, -127 and 84 from zero
    private let x3Raw = (32768 - 1028, 32768 - 127, 32768 + 84)
    private let x3Accelerometer = Vec3(-1028.0 / 1024, -127.0 / 1024, 84.0 / 1024)
    // Gravity in the body frame for that accelerometer, as the prototype of the stitch computes it
    private let x3DownBody = Vec3(0.98920772, -0.08082998, -0.12220717)

    private func read(_ data: Data, maxImuLength: Int? = nil) throws -> (Insta360Trailer?, RecordingByteSource) {
        let source = RecordingByteSource(data)
        let trailer = try maxImuLength.map { try Insta360TrailerReader.read(source, maxImuLength: $0) } ?? Insta360TrailerReader.read(source)
        return (trailer, source)
    }

    /// Two raw samples whose mean is `x3Raw`.
    private func x3ImuRecord() -> [UInt8] {
        S.record(3, S.rawImuSamples([(x3Raw.0 + 10, x3Raw.1 - 6, x3Raw.2 + 2), (x3Raw.0 - 10, x3Raw.1 + 6, x3Raw.2 - 2)]))
    }

    private func metadataRecord(_ metadata: [UInt8]) -> [UInt8] { S.record(1, metadata, format: 1) }

    /// An X3 photo: IMU samples, a thumbnail, then the metadata next to the tail, as the camera writes them.
    private func x3Photo(metadata: [UInt8]? = nil, thumbnailLength: Int = 2000) -> Data {
        S.file([x3ImuRecord(), S.record(2, [UInt8](repeating: 0x55, count: thumbnailLength)), metadataRecord(metadata ?? S.x3Metadata())])
    }

    // MARK: - Reading

    @Test("reads every field of the metadata and the mean of the raw accelerometer of an X3 photo")
    func x3Fields() throws {
        let trailer = try #require(read(x3Photo()).0)
        #expect(trailer.serial == S.x3Serial)
        #expect(trailer.cameraModel == S.x3Model)
        #expect(trailer.firmware == S.x3Firmware)
        #expect(trailer.offsetV1 == S.x3OffsetV1)
        #expect(trailer.offsetV3 == S.x3OffsetV3)
        #expect(trailer.offsetV6 == nil)
        #expect(trailer.imageWidth == 11968 && trailer.imageHeight == 5984)
        #expect(trailer.crop == SensorWindow(sourceWidth: 5952, sourceHeight: 5952, width: 5984, height: 5984, offsetX: 0, offsetY: 0))
        #expect(trailer.accelerometerRange == 32 && trailer.gyroscopeRange == 2000)
        #expect(trailer.isRawGyro)
        #expect(trailer.imuSampleCount == 2)
        #expect(Approx.equal(try #require(trailer.meanAccelerometer), x3Accelerometer, tolerance: 1e-6))
        #expect(!trailer.indexed)
    }

    @Test("takes the ranges of the IMU as floats too, and scales the raw samples by the accelerometer range")
    func floatRanges() throws {
        let trailer = try #require(read(x3Photo(metadata: S.x3Metadata(floatRanges: true))).0)
        #expect(trailer.accelerometerRange == 16 && trailer.gyroscopeRange == 1000)
        #expect(Approx.equal(try #require(trailer.meanAccelerometer), x3Accelerometer / 2, tolerance: 1e-6))
    }

    @Test("gives the raw accelerometer in units of the full scale when the trailer has no range")
    func noRange() throws {
        let trailer = try #require(read(x3Photo(metadata: S.x3Metadata(withRanges: false))).0)
        #expect(trailer.accelerometerRange == nil)
        #expect(Approx.equal(try #require(trailer.meanAccelerometer), x3Accelerometer / 32, tolerance: 1e-6))
    }

    @Test("reads samples of doubles when the metadata does not say the gyro is raw, leaving out broken ones")
    func doubleSamples() throws {
        let file = S.file([
            S.record(3, S.imuSamples([(-0.98, 0.1, 0.2), (.nan, 0, 0), (-1.02, 0.3, 0.0)])),
            metadataRecord(S.x3Metadata(rawGyro: nil)),
        ])
        let trailer = try #require(read(file).0)
        #expect(!trailer.isRawGyro)
        #expect(trailer.imuSampleCount == 3)
        #expect(Approx.equal(try #require(trailer.meanAccelerometer), Vec3(-1.0, 0.2, 0.1), tolerance: 1e-6))
    }

    @Test("reads the tail, the footer of the IMU record and its samples, and none of the thumbnail")
    func readBudget() throws {
        let thumbnailLength = 200 * 1024
        let file = x3Photo(thumbnailLength: thumbnailLength)
        let (trailer, source) = try read(file)
        #expect(trailer?.meanAccelerometer != nil)
        let reads = source.reads
        #expect(reads.count == 3)
        let imuStart = Int64(S.jpegStub.count)
        #expect(reads[0].offset == Int64(file.count - 64 * 1024) && reads[0].count == 64 * 1024, "the tail, metadata included")
        #expect(reads[1].offset == imuStart + 40 && reads[1].count == 6, "the footer of the IMU record")
        #expect(reads[2].offset == imuStart && reads[2].count == 40, "the two IMU samples")
    }

    @Test("reads a small file once")
    func smallFile() throws {
        let (_, source) = try read(x3Photo())
        #expect(source.reads.count == 1)
    }

    @Test("reads the first IMU samples only, up to the limit")
    func imuLimit() throws {
        let samples = (0..<1000).map { $0 < 10 ? (32768 + 1024, 32768, 32768) : (32768 - 1024, 32768, 32768) }
        let file = S.file([S.record(3, S.rawImuSamples(samples)), metadataRecord(S.x3Metadata())])
        let trailer = try #require(read(file, maxImuLength: 205).0)
        #expect(trailer.imuSampleCount == 10)
        #expect(Approx.equal(try #require(trailer.meanAccelerometer), Vec3(1, 0, 0), tolerance: 1e-6))
    }

    @Test("has no accelerometer without an IMU record")
    func noImu() throws {
        let trailer = try #require(read(S.file([metadataRecord(S.x3Metadata())])).0)
        #expect(trailer.meanAccelerometer == nil && trailer.imuSampleCount == 0)
        #expect(trailer.serial == S.x3Serial)
    }

    @Test("tells an Insta360 file without metadata, with nothing in it")
    func noMetadata() throws {
        let trailer = try #require(read(S.file([S.record(2, [UInt8](repeating: 1, count: 100))])).0)
        #expect(trailer.serial == nil && trailer.offsetV3 == nil)
        #expect(Insta360Calibration.calibration(of: trailer) == nil)
    }

    @Test("does not read metadata in another format than protobuf")
    func otherFormat() throws {
        let trailer = try #require(read(S.file([S.record(1, S.x3Metadata(), format: 2)])).0)
        #expect(trailer.serial == nil)
    }

    @Test("keeps the fields before the damage of a truncated metadata message")
    func truncatedMetadata() throws {
        // A V3 string cut short at the end of the message
        let metadata = S.x3Metadata(offsetV3: nil) + Array(S.pbStringField(54, S.x3OffsetV3).prefix(100))
        let trailer = try #require(read(S.file([metadataRecord(metadata)])).0)
        #expect(trailer.serial == S.x3Serial)
        #expect(trailer.offsetV1 == S.x3OffsetV1)
        #expect(trailer.imageWidth == 11968)
        #expect(trailer.isRawGyro)
        #expect(trailer.offsetV3 == nil)
    }

    @Test("ends the walk at a record running before the trailer, keeping what was read")
    func damagedWalk() throws {
        let damaged = [UInt8](repeating: 0, count: 10) + [0, 7] + S.u32le(1 << 20)
        let trailer = try #require(read(S.file([x3ImuRecord(), damaged, metadataRecord(S.x3Metadata())])).0)
        #expect(trailer.serial == S.x3Serial)
        #expect(trailer.meanAccelerometer == nil)
    }

    @Test("takes a file without the Insta360 tail as a flat one")
    func noTail() throws {
        let valid = x3Photo()
        #expect(try read(Data(S.jpegStub)).0 == nil, "too short")
        #expect(try read(Data(S.jpegStub + [UInt8](repeating: 0, count: 100))).0 == nil, "no magic")
        #expect(try read(S.file([metadataRecord(S.x3Metadata())], magic: "9c792b1ac55c40418d36ffb0d1d16b58")).0 == nil, "another magic")
        #expect(try read(S.file([metadataRecord(S.x3Metadata())], version: 2)).0 == nil, "version 2")
        #expect(try read(S.file([metadataRecord(S.x3Metadata())], trailerLength: valid.count * 2)).0 == nil, "a trailer longer than the file")
        #expect(try read(S.file([], trailerLength: 10)).0 == nil, "a trailer shorter than its tail")
    }

    @Test("hasTrailer finds the version 3 tail in the last 72 bytes, and refuses the rest")
    func hasTrailer() throws {
        let file = S.file([S.record(1, S.x3Metadata(), format: 1)], body: [UInt8](repeating: 0, count: 5000))
        let source = RecordingByteSource(file)
        #expect(try Insta360TrailerReader.hasTrailer(source))
        #expect(source.reads.count == 1 && source.reads[0].offset == Int64(file.count - 72) && source.reads[0].count == 72)
        #expect(try !Insta360TrailerReader.hasTrailer(RecordingByteSource(S.file([], magic: "9c792b1ac55c40418d36ffb0d1d16b58"))))
        #expect(try !Insta360TrailerReader.hasTrailer(RecordingByteSource(S.file([], version: 2))))
        #expect(try !Insta360TrailerReader.hasTrailer(RecordingByteSource(Data(repeating: 0, count: 1000))))
        #expect(try !Insta360TrailerReader.hasTrailer(RecordingByteSource(Data(repeating: 0, count: 10))))
    }

    // MARK: - Indexed trailers

    // An MP4 of no consequence before the trailer, as an .insv has it
    private let mp4: [UInt8] = (0..<5000).map { UInt8($0 * 7 % 251) }

    @Test("reads the 98-byte minimal indexed tail of insta360-rs after an MP4")
    func minimalIndexed() throws {
        let trailer = try #require(read(Data(mp4 + S.minimalIndexedTail)).0)
        #expect(trailer.indexed)
        #expect(trailer.cameraModel == "X5")
        #expect(trailer.serial == nil)
        #expect(Insta360Calibration.calibration(of: trailer) == nil)
    }

    @Test("reads the metadata and the IMU records padded to 128 KiB boundaries, in at most 4 reads")
    func paddedIndexed() throws {
        let imu = S.rawImuSamples([(32768 - 1024, 32768, 32768), (32768 - 1024, 32768, 32768)])
        let file = Data(mp4 + S.indexedTail(metadata: S.x5Metadata(), imu: imu, padTo: 128 * 1024))
        let (trailer, source) = try read(file)
        let t = try #require(trailer)
        #expect(t.indexed)
        #expect(t.cameraModel == S.x5Model)
        #expect(t.offsetV6 == S.x5OffsetV6)
        // The metadata says nothing of the IMU: samples of doubles, read as such
        #expect(t.imuSampleCount == 0)
        #expect(source.reads.count <= 4, "\(source.reads)")

        let raw = Data(mp4 + S.indexedTail(metadata: S.x5Metadata() + S.pbVarintField(62, 1), imu: imu, padTo: 128 * 1024))
        let (withImu, rawSource) = try read(raw)
        let r = try #require(withImu)
        #expect(r.imuSampleCount == 2)
        #expect(Approx.equal(try #require(r.meanAccelerometer), Vec3(-1.0 / 32, 0, 0), tolerance: 1e-6))
        #expect(rawSource.reads.count <= 4, "\(rawSource.reads)")
    }

    @Test("skips an entry of zeros, and ignores a record whose footer does not match its entry")
    func directoryEntries() throws {
        let zeroEntry = try #require(read(Data(mp4 + S.indexedTail(metadata: S.x5Metadata(), zeroEntry: true))).0)
        #expect(zeroEntry.cameraModel == S.x5Model)

        let badFooter = try #require(read(Data(mp4 + S.indexedTail(metadata: S.x5Metadata(), badMetadataFooter: true))).0)
        #expect(badFooter.indexed)
        #expect(badFooter.cameraModel == nil)
    }

    @Test("recognises a tail whose directory cannot be read, with nothing in it")
    func unreadableDirectory() throws {
        for length in [11, 64 * 1024 + 10, 1 << 30] {
            let trailer = try #require(read(Data(mp4 + S.indexedTail(metadata: S.x5Metadata(), directoryLength: length))).0, "directory of \(length) bytes")
            #expect(trailer.indexed)
            #expect(trailer.cameraModel == nil && trailer.offsetV6 == nil)
        }
    }

    @Test("decodes the fields of the newer cameras, and ignores those of another wire type")
    func newerFields() throws {
        let trailer = try #require(read(Data(mp4 + S.indexedTail(metadata: S.x5Metadata(groupIndex: 1)))).0)
        #expect(trailer.groupIdentity == S.x5GroupIdentity)
        #expect(trailer.groupIndex == 1)
        #expect(trailer.fileLayout == 2 && trailer.trackOrder == 1 && trailer.imageCategory == 2 && trailer.streamLayout == 4)

        let wrongTypes = try #require(read(S.file([metadataRecord(
            S.pbStringField(2, S.x5Model) + S.pbVarintField(26, 5) + S.pbStringField(79, "2") + S.pbFloatField(80, 1)
                + S.pbBytesField(129, [1]) + S.pbStringField(131, "3")
                // The first of each field of the right type is kept
                + S.pbVarintField(80, 2) + S.pbVarintField(80, 1)
        )])).0)
        #expect(wrongTypes.cameraModel == S.x5Model)
        #expect(!wrongTypes.indexed)
        #expect(wrongTypes.groupIdentity == nil && wrongTypes.fileLayout == nil)
        #expect(wrongTypes.trackOrder == 2)
        #expect(wrongTypes.imageCategory == nil && wrongTypes.streamLayout == nil)
    }

    @Test("has none of these fields in the trailer of an X3")
    func x3HasNoNewerFields() throws {
        let trailer = try #require(read(x3Photo()).0)
        #expect(!trailer.indexed)
        #expect(trailer.groupIdentity == nil && trailer.groupIndex == nil && trailer.fileLayout == nil
                && trailer.trackOrder == nil && trailer.streamLayout == nil)
    }

    @Test("the track order takes field 80, else field 131, else lens 0")
    func trackOrder() {
        let cases: [(Int?, Int?, Int, Insta360TrailerReader.TrackOrderSource)] = [
            (1, nil, 1, .field80), (1, 4, 1, .field80), (2, 4, 0, .field80),
            (0, 4, 1, .field131), (nil, 3, 0, .field131),
            (0, 0, 0, .default), (nil, 2, 0, .default), (nil, nil, 0, .default),
        ]
        for (trackOrder, streamLayout, lens, source) in cases {
            var trailer = Insta360Trailer()
            trailer.trackOrder = trackOrder
            trailer.streamLayout = streamLayout
            let order = Insta360TrailerReader.trackOrder(trailer)
            #expect(order.lensOfTrack0 == lens && order.source == source, "field 80 \(String(describing: trackOrder)), field 131 \(String(describing: streamLayout))")
        }
        let none = Insta360TrailerReader.trackOrder(nil)
        #expect(none.lensOfTrack0 == 0 && none.source == .default)
    }

    // MARK: - Calibration

    @Test("builds the Mei model of the V3 string of an X3, levelled by the accelerometer of the trailer")
    func v3Calibration() throws {
        let trailer = try #require(read(x3Photo()).0)
        let calibration = try #require(Insta360Calibration.calibration(of: trailer))
        #expect(calibration.model == .mei)
        #expect(calibration.source == .file)
        #expect(calibration.gravity == .imu)
        #expect(calibration.serial == S.x3Serial && calibration.cameraModel == S.x3Model)
        #expect(calibration.canvasSquare == 5952)
        #expect(calibration.window == nil, "the parse keeps canvas pixels; the probe applies the window of a video")
        #expect(Approx.equal(calibration.downBody, x3DownBody, tolerance: 1e-5))
        #expect(calibration.lenses.count == 2)

        let lens0 = calibration.lenses[0]
        #expect(lens0.xi == 1.948170 && lens0.fx == 4627.54 && lens0.fy == 4627.46)
        #expect(lens0.cx == 2967.48 && lens0.cy == 2999.85)
        #expect(lens0.yaw == -0.029 && lens0.pitch == -0.038 && lens0.roll == 89.510)
        #expect(lens0.k1 == 0.38808271 && lens0.k2 == 1.29547262 && lens0.k3 == -3.96876335)
        #expect(lens0.p1 == 0.00178320 && lens0.p2 == -0.00158561)
        #expect(lens0.radius == nil && lens0.k4 == 0 && lens0.k5 == 0)

        let lens1 = calibration.lenses[1]
        #expect(lens1.xi == 1.948170 && lens1.fx == 4615.53 && lens1.fy == 4615.53)
        #expect(lens1.cx == 8933.20 && lens1.cy == 2998.62)
        #expect(lens1.yaw == -0.030 && lens1.pitch == -0.086 && lens1.roll == 89.487)
        #expect(lens1.k1 == 0.39306432 && lens1.k2 == 1.25673521 && lens1.k3 == -3.90715361)
        #expect(lens1.p1 == -0.00147705 && lens1.p2 == 0.00090004)
    }

    @Test("falls back on the equidistant model of the V1 string without a usable V3 one")
    func v1Fallback() throws {
        for offsetV3 in [nil, "2_1_2_3", S.x3OffsetV3.replacingOccurrences(of: "4627.540", with: "x")] {
            let trailer = try #require(read(x3Photo(metadata: S.x3Metadata(offsetV3: offsetV3))).0)
            let calibration = try #require(Insta360Calibration.calibration(of: trailer))
            #expect(calibration.model == .equidistant, "V3 \(String(describing: offsetV3))")
            #expect(calibration.canvasSquare == 5952)
            let lens0 = calibration.lenses[0], lens1 = calibration.lenses[1]
            #expect(lens0.radius == 2905.880 && lens0.cx == 2960.630 && lens0.cy == 3009.220)
            #expect(lens0.yaw == 0.171 && lens0.pitch == 0.125 && lens0.roll == 89.532)
            #expect(lens1.radius == 2897.780 && lens1.cx == 8937.430 && lens1.cy == 3000.010)
            #expect(lens1.yaw == -0.013 && lens1.pitch == -0.020 && lens1.roll == 89.463)
            #expect(lens0.xi == nil && lens0.fx == nil)
        }
    }

    @Test("skips a V3 string whose packed word names another version, for the V1 one")
    func packedVersion() throws {
        let otherVersion = S.x3OffsetV3.replacingOccurrences(of: "_199424", with: "_\((4 << 16) | 0x0B00)")
        #expect(Insta360Calibration.parseV3(otherVersion) == nil)
        let trailer = try #require(read(x3Photo(metadata: S.x3Metadata(offsetV3: otherVersion))).0)
        let calibration = try #require(Insta360Calibration.calibration(of: trailer))
        #expect(calibration.model == .equidistant)
    }

    @Test("has no calibration without a calibration string")
    func noString() throws {
        let trailer = try #require(read(x3Photo(metadata: S.x3Metadata(offsetV1: nil, offsetV3: nil))).0)
        #expect(Insta360Calibration.calibration(of: trailer) == nil)
    }

    @Test("levels with the accelerometer given when the trailer has none, upright without any, the trailer's first")
    func gravitySources() throws {
        let without = try #require(read(S.file([metadataRecord(S.x3Metadata())])).0)
        let upright = try #require(Insta360Calibration.calibration(of: without))
        #expect(upright.downBody == Vec3(1, 0, 0) && upright.gravity == .none)
        let given = try #require(Insta360Calibration.calibration(of: without, accelerometer: Vec3(-1.003906, -0.124023, 0.082031)))
        #expect(Approx.equal(given.downBody, x3DownBody, tolerance: 1e-6) && given.gravity == .imu)

        let with = try #require(read(x3Photo()).0)
        let preferred = try #require(Insta360Calibration.calibration(of: with, accelerometer: Vec3(0, 0, 1)))
        #expect(Approx.equal(preferred.downBody, x3DownBody, tolerance: 1e-5))
    }

    @Test("the string parsers refuse strings of another length or lens count")
    func parserRefusals() {
        #expect(Insta360Calibration.parseV3(S.x3OffsetV1) == nil)
        #expect(Insta360Calibration.parseV1(S.x3OffsetV3) == nil)
        #expect(Insta360Calibration.parseV3(S.x3OffsetV3.replacingOccurrences(of: "2_1.948170", with: "3_1.948170")) == nil)
        #expect(Insta360Calibration.parseV1("") == nil)
        #expect(Insta360Calibration.parseV1(S.x3OffsetV1.replacingOccurrences(of: "_5952_", with: "_0_")) == nil, "no canvas")
        #expect(Insta360Calibration.parseV6(S.x3OffsetV3) == nil)
    }

    @Test("reads a V6 string with the five radial terms of the Mei model, and leaves the others out")
    func v6String() throws {
        // A V6 string built from the X3 V3 values: k4 k5 after k3, p3 p4 after p2, then s1..s4, per lens
        let v3 = S.x3OffsetV3.split(separator: "_").map(String.init)
        func v6Lens(_ index: Int) -> String {
            let t = Array(v3[(1 + index * 19)..<(1 + (index + 1) * 19)])
            return (t[0..<14] + ["0.01", "0.02"] + t[14..<16] + ["0.03", "0.04", "0", "0", "0", "0"] + t[16...]).joined(separator: "_")
        }
        let packed = (6 << 16) | (Int(v3.last!)! & 0xFFFF)
        let v6 = "2_\(v6Lens(0))_\(v6Lens(1))_\(packed)"
        let fromV6 = try #require(Insta360Calibration.parseV6(v6))
        let fromV3 = try #require(Insta360Calibration.parseV3(S.x3OffsetV3))
        #expect(fromV6.model == .mei)
        #expect(fromV6.canvasSquare == fromV3.canvasSquare)
        for i in 0..<2 {
            #expect(fromV6.lenses[i].k4 == 0.01 && fromV6.lenses[i].k5 == 0.02, "lens \(i)")
            // p3 and p4 (0.03 and 0.04) are read nowhere: the rest is the V3 lens
            var stripped = fromV6.lenses[i]
            stripped.k4 = 0; stripped.k5 = 0
            #expect(stripped == fromV3.lenses[i], "lens \(i)")
        }
        #expect(Insta360Calibration.parseV3(v6) == nil)
    }

    @Test("reads the V6 string of an X5 trailer when there is no V3 one")
    func x5V6() throws {
        let trailer = try #require(read(Data([UInt8](repeating: 0, count: 100) + S.indexedTail(metadata: S.x5Metadata()))).0)
        let calibration = try #require(Insta360Calibration.calibration(of: trailer))
        #expect(calibration.model == .mei)
        #expect(calibration.cameraModel == S.x5Model)
        #expect(calibration.canvasSquare == 5952)
        #expect(calibration.lenses.map { ($0.k4, $0.k5) }.allSatisfy { $0 == (S.x5K4, S.x5K5) })
        #expect(calibration.lenses[1].fx == 4615.53)
        #expect(calibration.lenses[1].p2 == 0.00090004)
    }

    @Test("skips a V6 string whose packed word names another version")
    func v6PackedVersion() {
        #expect(Insta360Calibration.parseV6(S.x5OffsetV6) != nil)
        #expect(Insta360Calibration.parseV6(S.x5OffsetV6.replacingOccurrences(of: "_394240", with: "_199424")) == nil)
    }
}
