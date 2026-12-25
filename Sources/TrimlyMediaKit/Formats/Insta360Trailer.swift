//
//  Insta360Trailer.swift
//  TrimlyMediaKit
//
//  The trailer Insta360 cameras append to their files. A .insv video is an
//  MP4 that ends with the records of the camera: the last 72 bytes are 32
//  reserved bytes, the size of the trailer (u32 LE, these 72 bytes included),
//  its version (u32 LE, 3) and the ASCII magic. Each record is its payload
//  followed by a footer of 6 bytes: format (u8), id (u8), payload length
//  (u32 LE). Record 1 holds the metadata as protobuf, the calibration strings
//  among them; record 3 the samples of the accelerometer and the gyroscope.
//
//  Two layouts of the records exist. On the X3 and older cameras they are
//  walked backwards from the tail, the metadata record last, so the
//  calibration sits in the last 2 KB of the file. From the X4 on the record
//  before the tail is a directory, id 0 and format 0, of 10-byte entries that
//  give the place of every record: the records are padded (to 128 KiB
//  boundaries on the X5) and cannot be walked backwards. The trailer may
//  then sit in an MP4 box of type `inst`, whose 8-byte header the trailer
//  size leaves out (it does on the X5).
//
//  Ported from raw360-formats `lib/src/insta360_trailer.dart` (MIT). The
//  field numbers are those of telemetry-parser, and of insta360-rs and
//  GyroView for the newer cameras (26, 79, 80, 129, 131). See
//  THIRD_PARTY_NOTICES.md.
//

import Foundation

/// What the trailer of an Insta360 file says. A field the metadata does not
/// have is nil; all of them are when the trailer has no readable metadata
/// record, which still tells the file is a raw dual fisheye one.
package nonisolated struct Insta360Trailer: Hashable, Sendable {
    /// Serial number of the camera (field 1).
    package var serial: String?
    /// Name of the camera, "Insta360 X3" (field 2).
    package var cameraModel: String?
    /// Firmware version, "v1.0.93_build1" (field 3).
    package var firmware: String?
    /// Calibration string V1, an equidistant fisheye per lens (field 5, or its factory copy 17).
    package var offsetV1: String?
    /// Calibration string V3, the Mei model per lens (field 54, or 56).
    package var offsetV3: String?
    /// Calibration string V6 of the newer cameras (field 111, or 112).
    package var offsetV6: String?
    /// Size of the picture the camera took (field 19).
    package var imageWidth: Int?
    package var imageHeight: Int?
    /// Window of the sensor the picture was cut from (field 27).
    package var crop: SensorWindow?
    /// Full scale of the accelerometer in g and of the gyroscope in degrees per second (field 65).
    package var accelerometerRange: Double?
    package var gyroscopeRange: Double?
    /// Whether the IMU record holds raw 20-byte samples (field 62) rather than 56-byte ones.
    package var isRawGyro = false
    /// Mean of the accelerometer samples read (x, y, z in the frame of the
    /// IMU): in g, or in units of the full scale when the trailer does not
    /// give it (only its direction matters for levelling). Nil without samples.
    package var meanAccelerometer: SIMD3<Double>?
    /// Number of accelerometer samples in `meanAccelerometer`.
    package var imuSampleCount = 0
    /// The recording a file belongs to (field 26.3).
    package var groupIdentity: String?
    /// Index of the file in its recording (field 26.2).
    package var groupIndex: Int?
    /// How the camera stored the video (field 79): 0 unknown, 1 one file per lens, 2 one track per lens.
    package var fileLayout: Int?
    /// Which lens the first video track holds (field 80): 0 unknown, 1 lens 1
    /// (the second lens of the calibration strings), 2 lens 0. 1 on every X4
    /// and X5 file seen.
    package var trackOrder: Int?
    /// What the picture is (field 129): 2 a double fisheye, 6 an equirect the camera stitched itself.
    package var imageCategory: Int?
    /// How the lenses are laid out (field 131): 1 one stream, 2 separate
    /// files, 3 two tracks, 4 two tracks with lens 1 in track 0.
    package var streamLayout: Int?
    /// Whether the records were found through the directory of an indexed
    /// trailer (X4 and later) rather than walked backwards (X3 and older).
    package var indexed = false

    package init() {}
}

package nonisolated enum Insta360TrailerReader {
    /// The ASCII magic that ends a version 3 Insta360 trailer.
    package static let magic = "8db42d694ccc418790edff439fe026bf"

    /// Most bytes of the metadata record read (about 2 KB on the X3, 4 KB on
    /// the X5): a longer one is taken as damaged.
    package static let maxMetadataLength = 1024 * 1024

    /// Most bytes of the IMU record read for the mean of the accelerometer:
    /// a long video has many MB, of which the first ones (about 50 seconds
    /// of raw samples on the X3) are enough to level the recording at the
    /// cost of a short read over the network.
    package static let maxImuLength = 1024 * 1024

    private static let tailLength = 72
    private static let trailerVersion = 3
    private static let footerLength = 6
    private static let metadataRecord: UInt8 = 1
    private static let imuRecord: UInt8 = 3
    private static let frameTimesRecord: UInt8 = 4
    private static let protobufFormat: UInt8 = 1
    private static let directoryEntryLength = 10
    private static let maxDirectoryLength = 64 * 1024
    /// Bytes read at once from the end of the file: on the X3 they hold the
    /// metadata record whole, and the footer of the record before it, so that
    /// a file costs two reads (three with its accelerometer).
    private static let tailChunkLength = 64 * 1024
    /// Bound on the records walked, so that a damaged trailer cannot loop.
    private static let maxRecords = 64
    private static let rawImuSampleLength = 20
    private static let imuSampleLength = 56
    private static let rawImuZero = 32768.0

    /// Whether the file ends with the trailer of an Insta360 camera (version
    /// 3): reads its last 72 bytes only.
    package static func hasTrailer(_ source: MediaByteSource) throws -> Bool {
        let fileSize = source.length
        guard fileSize >= Int64(tailLength) else { return false }
        let tail = [UInt8](try source.read(at: fileSize - Int64(tailLength), count: tailLength))
        guard tail.count == tailLength, endsWithMagic(tail) else { return false }
        return u32le(tail, 36) == trailerVersion
    }

    /// Reads the trailer of the Insta360 file `source` reads; nil for a file
    /// without a version 3 trailer. Reads the end of the file first. An
    /// indexed trailer gives the place of the metadata and the IMU records in
    /// its directory; an older one is walked backwards, a footer at a time,
    /// as far as these two records only. A damaged record ends the walk, and
    /// a damaged directory the reading: the trailer then has what was read
    /// before it, nothing at worst. Errors of `source` are not caught.
    package static func read(_ source: MediaByteSource, maxImuLength: Int = maxImuLength) throws -> Insta360Trailer? {
        guard let located = try locate(source, wanted: [metadataRecord, imuRecord]) else { return nil }
        let bytes = located.bytes
        let indexed = located.indexed
        let records = located.records
        let metadata = located.metadata

        var meanAccelerometer: SIMD3<Double>?
        var sampleCount = 0
        if let record = records[imuRecord] {
            let sampleLength = metadata.isRawGyro ? rawImuSampleLength : imuSampleLength
            let count = min(record.length, max(0, maxImuLength)) / sampleLength
            var samples: [UInt8]?
            if count > 0 {
                // The footer of a record found through the directory tells that the directory is right, when it is
                // read anyway
                samples = indexed && record.length <= maxImuLength
                    ? checkedPayload(try bytes.at(record.start, record.length + footerLength), record, id: imuRecord)
                    : try bytes.at(record.start, count * sampleLength)
            }
            if let samples {
                meanAccelerometer = metadata.isRawGyro
                    ? meanRawAccelerometer(samples, count: count, range: metadata.accelerometerRange)
                    : meanDoubleAccelerometer(samples, count: count)
                sampleCount = meanAccelerometer == nil ? 0 : count
            }
        }

        var trailer = Insta360Trailer()
        trailer.serial = metadata.serial
        trailer.cameraModel = metadata.cameraModel
        trailer.firmware = metadata.firmware
        trailer.offsetV1 = metadata.offsetV1 ?? metadata.offsetV1Factory
        trailer.offsetV3 = metadata.offsetV3 ?? metadata.offsetV3Copy
        trailer.offsetV6 = metadata.offsetV6 ?? metadata.offsetV6Copy
        trailer.imageWidth = metadata.imageWidth
        trailer.imageHeight = metadata.imageHeight
        trailer.crop = metadata.crop
        trailer.accelerometerRange = metadata.accelerometerRange
        trailer.gyroscopeRange = metadata.gyroscopeRange
        trailer.isRawGyro = metadata.isRawGyro
        trailer.meanAccelerometer = meanAccelerometer
        trailer.imuSampleCount = sampleCount
        trailer.groupIdentity = metadata.groupIdentity
        trailer.groupIndex = metadata.groupIndex
        trailer.fileLayout = metadata.fileLayout
        trailer.trackOrder = metadata.trackOrder
        trailer.imageCategory = metadata.imageCategory
        trailer.streamLayout = metadata.streamLayout
        trailer.indexed = indexed
        return trailer
    }

    /// The tail, the records found and the metadata, decoded and as it is:
    /// what `read`, `motionRecords` and `metadataPayload` start from. Nil
    /// without a version 3 trailer.
    private static func locate(_ source: MediaByteSource, wanted: Set<UInt8>) throws -> (
        bytes: CachedBytes, indexed: Bool, records: [UInt8: Record], metadata: Metadata, metadataPayload: Data?
    )? {
        let fileSize = source.length
        guard fileSize >= Int64(tailLength) else { return nil }
        let tailStart = max(0, fileSize - Int64(tailChunkLength))
        let tail = [UInt8](try source.read(at: tailStart, count: Int(fileSize - tailStart)))
        guard Int64(tail.count) == fileSize - tailStart, endsWithMagic(tail) else { return nil }
        let end = tail.count - tailLength
        let trailerLength = u32le(tail, end + 32)
        let version = u32le(tail, end + 36)
        guard version == trailerVersion, trailerLength >= tailLength, Int64(trailerLength) <= fileSize else { return nil }
        let payloadStart = fileSize - Int64(trailerLength)
        let bytes = CachedBytes(source: source, tailStart: tailStart, tail: tail)

        let lastFooterOffset = fileSize - Int64(tailLength) - Int64(footerLength)
        let lastFooter = lastFooterOffset >= payloadStart ? try bytes.at(lastFooterOffset, footerLength) : nil
        let indexed = lastFooter.map { $0[0] == 0 && $0[1] == 0 } ?? false
        let records = indexed
            ? try indexedRecords(bytes, directoryFooter: lastFooter!, fileSize: fileSize, payloadStart: payloadStart, wanted: wanted)
            : try walkedRecords(bytes, fileSize: fileSize, payloadStart: payloadStart, wanted: wanted)

        var metadata = Metadata()
        var metadataPayload: Data?
        if let record = records[metadataRecord], record.format == protobufFormat, record.length <= maxMetadataLength {
            let payload: [UInt8]? = indexed
                ? checkedPayload(try bytes.at(record.start, record.length + footerLength), record, id: metadataRecord)
                : try bytes.at(record.start, record.length)
            metadataPayload = payload.map { Data($0) }
            if let metadataPayload { metadata.decode(metadataPayload) }
        }
        return (bytes, indexed, records, metadata, metadataPayload)
    }

    /// The metadata record's protobuf message, for a reader of fields that are
    /// not the picture's geometry. Nil without a trailer or a readable record.
    package static func metadataPayload(_ source: MediaByteSource) throws -> Data? {
        try locate(source, wanted: [metadataRecord])?.metadataPayload
    }

    /// Where the motion of a recording is: the IMU record (accelerometer and
    /// gyroscope samples, on the camera's clock) and the record of the
    /// frames' times on that clock (id 4: a u64 time and an f64 exposure per
    /// frame, microseconds — measured on an X5: one entry per frame, but 10–12
    /// more than the frames at 59.94 fps, see `firstFrameTime`),
    /// with what the metadata says about the samples. Nil without a trailer
    /// or an IMU record.
    package nonisolated struct MotionRecords: Sendable {
        package var imuStart: Int64
        package var imuLength: Int
        package var frameTimesStart: Int64?
        package var frameTimesLength = 0
        package var isRawGyro: Bool
        package var accelerometerRange: Double?
        package var gyroscopeRange: Double?
        /// The time of the video's first frame on the IMU's clock (field 24).
        /// Measured on an X5 at 59.94 fps: the record of the frames' times
        /// begins 5–7 entries before it — field 24 equals one of its stamps to the microsecond — and image motion agrees with the
        /// gyroscope on this clock, not on the first stamp's.
        package var firstFrameTime: UInt64?
    }

    package static func motionRecords(_ source: MediaByteSource) throws -> MotionRecords? {
        guard let located = try locate(source, wanted: [metadataRecord, imuRecord, frameTimesRecord]),
              let imu = located.records[imuRecord], imu.length > 0 else { return nil }
        var result = MotionRecords(
            imuStart: imu.start, imuLength: imu.length,
            isRawGyro: located.metadata.isRawGyro,
            accelerometerRange: located.metadata.accelerometerRange,
            gyroscopeRange: located.metadata.gyroscopeRange,
            firstFrameTime: located.metadata.firstFrameTime
        )
        if let frames = located.records[frameTimesRecord], frames.length > 0 {
            result.frameTimesStart = frames.start
            result.frameTimesLength = frames.length
        }
        return result
    }

    // MARK: - Track order

    package nonisolated enum TrackOrderSource: Sendable, Equatable {
        case field80
        case field131
        case `default`
    }

    /// The lens that video track 0 of a two-track Insta360 file holds, and
    /// what said so: field 80 (1: lens 1, 2: lens 0), else field 131 (4: lens
    /// 1, 3: lens 0), else lens 0 (raw360's reading of an absent field). Lens
    /// 0 is the first lens of the calibration strings. Field 80 = 2 and field
    /// 131 = 3 have not been seen on a real file.
    package static func trackOrder(_ trailer: Insta360Trailer?) -> (lensOfTrack0: Int, source: TrackOrderSource) {
        switch trailer?.trackOrder {
        case 1: return (1, .field80)
        case 2: return (0, .field80)
        default: break
        }
        switch trailer?.streamLayout {
        case 4: return (1, .field131)
        case 3: return (0, .field131)
        default: break
        }
        return (0, .default)
    }

    // MARK: - Records

    private struct Record {
        var format: UInt8
        var start: Int64
        var length: Int
    }

    /// The records of a sequential trailer, walked backwards from the tail:
    /// each footer gives the length of the payload before it.
    private static func walkedRecords(
        _ bytes: CachedBytes, fileSize: Int64, payloadStart: Int64, wanted: Set<UInt8>
    ) throws -> [UInt8: Record] {
        var found: [UInt8: Record] = [:]
        var recordEnd = fileSize - Int64(tailLength)
        var count = 0
        while count < maxRecords, recordEnd - Int64(footerLength) >= payloadStart {
            count += 1
            guard let footer = try bytes.at(recordEnd - Int64(footerLength), footerLength) else { break }
            let format = footer[0]
            let id = footer[1]
            let length = u32le(footer, 2)
            let start = recordEnd - Int64(footerLength) - Int64(length)
            if start < payloadStart { break }
            if wanted.contains(id), found[id] == nil {
                found[id] = Record(format: format, start: start, length: length)
            }
            if found.count == wanted.count { break }
            recordEnd = start
        }
        return found
    }

    /// The records of an indexed trailer, from its directory, the record
    /// whose footer `directoryFooter` ends next to the tail. Each entry is
    /// the id, the format, the length of the payload and its offset from
    /// `payloadStart`, all little-endian, id first unlike a footer; an entry
    /// of zeros is padding. An entry that points out of the records is left
    /// out, and a directory of a length that is no whole number of entries
    /// gives no record at all.
    private static func indexedRecords(
        _ bytes: CachedBytes, directoryFooter: [UInt8], fileSize: Int64, payloadStart: Int64, wanted: Set<UInt8>
    ) throws -> [UInt8: Record] {
        let length = u32le(directoryFooter, 2)
        let directoryStart = fileSize - Int64(tailLength) - Int64(footerLength) - Int64(length)
        guard length % directoryEntryLength == 0, length <= maxDirectoryLength, directoryStart >= payloadStart,
              let directory = try bytes.at(directoryStart, length) else {
            return [:]
        }
        var found: [UInt8: Record] = [:]
        for entry in stride(from: 0, to: length, by: directoryEntryLength) {
            if directory[entry..<(entry + directoryEntryLength)].allSatisfy({ $0 == 0 }) { continue }
            let id = directory[entry]
            let format = directory[entry + 1]
            let recordLength = u32le(directory, entry + 2)
            let start = payloadStart + Int64(u32le(directory, entry + 6))
            if start + Int64(recordLength) + Int64(footerLength) > directoryStart { continue }
            if wanted.contains(id), found[id] == nil {
                found[id] = Record(format: format, start: start, length: recordLength)
            }
        }
        return found
    }

    /// The payload of the record `id` out of `bytes`, its payload and its
    /// footer, when the footer agrees with the directory entry that gave
    /// `record`; nil otherwise.
    private static func checkedPayload(_ bytes: [UInt8]?, _ record: Record, id: UInt8) -> [UInt8]? {
        guard let bytes, bytes.count >= record.length + footerLength else { return nil }
        let footer = record.length
        guard bytes[footer] == record.format, bytes[footer + 1] == id, u32le(bytes, footer + 2) == record.length else {
            return nil
        }
        return Array(bytes[0..<record.length])
    }

    // MARK: - Bytes

    /// Bytes of the file: out of the tail read first when they are in it, else read.
    private struct CachedBytes {
        let source: MediaByteSource
        let tailStart: Int64
        let tail: [UInt8]

        /// The `length` bytes at `offset`, nil when the file has fewer.
        func at(_ offset: Int64, _ length: Int) throws -> [UInt8]? {
            let start = offset - tailStart
            if start >= 0, Int(start) + length <= tail.count {
                return Array(tail[Int(start)..<(Int(start) + length)])
            }
            let bytes = [UInt8](try source.read(at: offset, count: length))
            return bytes.count < length ? nil : bytes
        }
    }

    private static func endsWithMagic(_ bytes: [UInt8]) -> Bool {
        let magic = Array(magic.utf8)
        guard bytes.count >= magic.count else { return false }
        return bytes[(bytes.count - magic.count)...].elementsEqual(magic)
    }

    package static func u32le(_ bytes: [UInt8], _ offset: Int) -> Int {
        Int(bytes[offset]) | Int(bytes[offset + 1]) << 8 | Int(bytes[offset + 2]) << 16 | Int(bytes[offset + 3]) << 24
    }

    private static func u16le(_ bytes: [UInt8], _ offset: Int) -> Int {
        Int(bytes[offset]) | Int(bytes[offset + 1]) << 8
    }

    private static func f64le(_ bytes: [UInt8], _ offset: Int) -> Double {
        var pattern: UInt64 = 0
        for i in 0..<8 { pattern |= UInt64(bytes[offset + i]) << (8 * UInt64(i)) }
        return Double(bitPattern: pattern)
    }

    /// Mean of the accelerometer of `count` raw samples, scaled by `range` (in
    /// g) over the half span of the u16 values.
    private static func meanRawAccelerometer(_ samples: [UInt8], count: Int, range: Double?) -> SIMD3<Double>? {
        guard count > 0, samples.count >= count * rawImuSampleLength else { return nil }
        let scale = (range ?? 1) / rawImuZero
        var sum = SIMD3<Double>(0, 0, 0)
        for i in 0..<count {
            let sample = i * rawImuSampleLength + 8
            sum += SIMD3<Double>(Double(u16le(samples, sample)) - rawImuZero, Double(u16le(samples, sample + 2)) - rawImuZero, Double(u16le(samples, sample + 4)) - rawImuZero)
        }
        return sum / Double(count) * scale
    }

    /// Mean of the accelerometer of `count` samples of doubles, leaving out
    /// the ones that are not finite.
    private static func meanDoubleAccelerometer(_ samples: [UInt8], count: Int) -> SIMD3<Double>? {
        guard samples.count >= count * imuSampleLength else { return nil }
        var sum = SIMD3<Double>(0, 0, 0)
        var used = 0
        for i in 0..<count {
            let sample = i * imuSampleLength + 8
            let a = SIMD3<Double>(f64le(samples, sample), f64le(samples, sample + 8), f64le(samples, sample + 16))
            if a.x.isFinite, a.y.isFinite, a.z.isFinite {
                sum += a
                used += 1
            }
        }
        return used == 0 ? nil : sum / Double(used)
    }

    // MARK: - Metadata

    /// The fields of the metadata record the reader keeps, the first of each.
    private struct Metadata {
        var serial, cameraModel, firmware: String?
        var offsetV1, offsetV1Factory, offsetV3, offsetV3Copy, offsetV6, offsetV6Copy: String?
        var imageWidth, imageHeight: Int?
        var crop: SensorWindow?
        var accelerometerRange, gyroscopeRange: Double?
        var isRawGyro = false
        var firstFrameTime: UInt64?
        var groupIdentity: String?
        var groupIndex, fileLayout, trackOrder, imageCategory, streamLayout: Int?

        /// Reads the protobuf message; a damaged message keeps the fields before the damage.
        mutating func decode(_ bytes: Data) {
            for field in ProtobufWireReader.lenientFields(bytes) {
                switch field.number {
                case 1: serial = serial ?? field.string
                case 2: cameraModel = cameraModel ?? field.string
                case 3: firmware = firmware ?? field.string
                case 5: offsetV1 = offsetV1 ?? field.string
                case 17: offsetV1Factory = offsetV1Factory ?? field.string
                case 19 where field.isLengthDelimited: decodeDimension(field.bytes!)
                case 24 where field.wireType == ProtoField.varint: firstFrameTime = firstFrameTime ?? field.integer
                case 26 where field.isLengthDelimited && groupIdentity == nil && groupIndex == nil: decodeGroup(field.bytes!)
                case 27 where field.isLengthDelimited: crop = crop ?? Self.decodeCrop(field.bytes!)
                case 54: offsetV3 = offsetV3 ?? field.string
                case 56: offsetV3Copy = offsetV3Copy ?? field.string
                case 62 where field.wireType == ProtoField.varint: isRawGyro = field.integer != 0
                case 65 where field.isLengthDelimited: decodeImuRanges(field.bytes!)
                case 79 where field.wireType == ProtoField.varint: fileLayout = fileLayout ?? Int(clamping: field.integer)
                case 80 where field.wireType == ProtoField.varint: trackOrder = trackOrder ?? Int(clamping: field.integer)
                case 111: offsetV6 = offsetV6 ?? field.string
                case 112: offsetV6Copy = offsetV6Copy ?? field.string
                case 129 where field.wireType == ProtoField.varint: imageCategory = imageCategory ?? Int(clamping: field.integer)
                case 131 where field.wireType == ProtoField.varint: streamLayout = streamLayout ?? Int(clamping: field.integer)
                default: break
                }
            }
        }

        private mutating func decodeDimension(_ bytes: Data) {
            for field in ProtobufWireReader.lenientFields(bytes) where field.wireType == ProtoField.varint {
                switch field.number {
                case 1: imageWidth = imageWidth ?? Int(clamping: field.integer)
                case 2: imageHeight = imageHeight ?? Int(clamping: field.integer)
                default: break
                }
            }
        }

        /// The recording a file belongs to: its type (1), the index of the file
        /// (2), the identity of the recording (3) and the number of its files (4).
        private mutating func decodeGroup(_ bytes: Data) {
            for field in ProtobufWireReader.lenientFields(bytes) {
                switch field.number {
                case 2 where field.wireType == ProtoField.varint:
                    groupIndex = groupIndex ?? Int(clamping: field.integer)
                case 3 where field.isLengthDelimited:
                    if let identity = field.string?.trimmingCharacters(in: .whitespacesAndNewlines), !identity.isEmpty {
                        groupIdentity = groupIdentity ?? identity
                    }
                default: break
                }
            }
        }

        private static func decodeCrop(_ bytes: Data) -> SensorWindow {
            var values = [Int](repeating: 0, count: 6)
            for field in ProtobufWireReader.lenientFields(bytes) where field.wireType == ProtoField.varint && (1...6).contains(field.number) {
                values[field.number - 1] = Int(clamping: field.integer)
            }
            return SensorWindow(sourceWidth: values[0], sourceHeight: values[1], width: values[2], height: values[3], offsetX: values[4], offsetY: values[5])
        }

        /// The X3 writes both ranges as varints (32 g, 2000 degrees per
        /// second); the schema has them as floats.
        private mutating func decodeImuRanges(_ bytes: Data) {
            for field in ProtobufWireReader.lenientFields(bytes) {
                switch field.number {
                case 1: accelerometerRange = accelerometerRange ?? field.asDouble
                case 2: gyroscopeRange = gyroscopeRange ?? field.asDouble
                default: break
                }
            }
        }
    }
}
