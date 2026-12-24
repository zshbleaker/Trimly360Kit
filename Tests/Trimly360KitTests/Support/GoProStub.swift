//
//  GoProStub.swift
//  Trimly360KitTests
//
//  Synthetic GoPro .360 files: the moov box of a GoPro MAX recording, as the
//  real file has it (seven tracks: video 1, the sound, the timecode, two
//  metadata tracks, video 6, then the ambisonic sound; handler names are
//  counted strings, as QuickTime writes them). Ported from raw360-formats
//  `test/fixtures/gopro.stub.dart` (MIT, see THIRD_PARTY_NOTICES.md).
//

import Foundation

nonisolated enum GoProStub {
    private static func video(_ trackID: Int, _ width: Int, _ height: Int, _ bitDepth: Int) -> [UInt8] {
        MP4Fixture.videoTrack(
            [], width: width, height: height,
            config: MP4Fixture.hvcC(profile: bitDepth == 10 ? 2 : 1, bitDepth: bitDepth),
            timescale: 30000, timeToSample: [(30, 1001)], trackID: trackID,
            handlerType: "vide", handlerName: "GoPro H.265", countedHandlerName: true, durationTicks: 30030
        )
    }

    /// The moov box of a GoPro .360 whose two video tracks are `width` × `height`
    /// (4096 × 1344 on the MAX, 5888 × 1920 or 5952 × 1920 on the MAX 2);
    /// `secondWidth` gives the second video track another width.
    static func moov(width: Int = 4096, height: Int = 1344, secondWidth: Int? = nil, bitDepth: Int = 8) -> [UInt8] {
        MP4Fixture.moov([
            video(1, width, height, bitDepth),
            MP4Fixture.entryTrack("mp4a", handlerType: "soun", handlerName: "GoPro AAC", trackID: 2, counted: true),
            MP4Fixture.entryTrack("tmcd", handlerType: "tmcd", handlerName: "GoPro TCD", trackID: 3, counted: true),
            MP4Fixture.entryTrack("gpmd", handlerType: "meta", handlerName: "GoPro MET", trackID: 4, counted: true),
            MP4Fixture.entryTrack("fdsc", handlerType: "meta", handlerName: "GoPro SOS", trackID: 5, counted: true),
            video(6, secondWidth ?? width, height, bitDepth),
            MP4Fixture.entryTrack("in32", handlerType: "soun", handlerName: "GoPro AMB", trackID: 7, counted: true),
        ])
    }

    /// A GoPro .360 file: ftyp, the media data, then the moov box.
    static func file(width: Int = 4096, height: Int = 1344, secondWidth: Int? = nil, bitDepth: Int = 8) -> Data {
        MP4Fixture.file(moov(width: width, height: height, secondWidth: secondWidth, bitDepth: bitDepth), moovAtEnd: true)
    }

    /// One-second gpmd packets with changing camera tilt. `cameraOrientation`
    /// adds a CORI stream (two samples a packet, as GRAV has): the camera
    /// turning about z by `turnDegrees` a packet, so the attitude reader has
    /// something to read beside the gravity.
    static func fileWithGravity(
        wideOffsets: Bool = false, fixedSize: Bool = false, samplesPerChunk: Int = 1, packetCount: Int = 2,
        imageOrientation: [Int]? = nil, cameraOrientation: Bool = false, turnDegrees: Double = 10
    ) -> Data {
        func packet(_ index: Int, _ gravity: [Int]) -> [UInt8] {
            let stream = klv("SCAL", 115, 2, 1, MP4Fixture.uint16(10000))
                + klv("GRAV", 115, 6, 2, (gravity + gravity).flatMap(MP4Fixture.uint16))
            var nested = klv("STRM", 0, 1, stream.count, stream)
            if let imageOrientation {
                let orientation = klv("SCAL", 115, 2, 1, MP4Fixture.uint16(10000))
                    + klv("IORI", 115, 8, 2, (imageOrientation + imageOrientation).flatMap(MP4Fixture.uint16))
                nested += klv("STRM", 0, 1, orientation.count, orientation)
            }
            if cameraOrientation {
                let half = Double(index) * turnDegrees * .pi / 360
                let quaternion = [cos(half), 0, 0, sin(half)].flatMap { int16($0 * 10000) }
                let camera = klv("SCAL", 115, 2, 1, MP4Fixture.uint16(10000))
                    + klv("CORI", 115, 8, 2, quaternion + quaternion)
                nested += klv("STRM", 0, 1, camera.count, camera)
            }
            return klv("DEVC", 0, 1, nested.count, nested)
        }
        let packets = (0..<packetCount).map { packet($0, $0 % 2 == 0 ? [0, 6000, 8000] : [6000, 8000, 0]) }
        let offset = MP4Fixture.ftyp.count + 8
        let offsets = stride(from: 0, to: packetCount, by: samplesPerChunk).map { offset + $0 * packets[0].count }
        let chunks = MP4Fixture.fullBox(wideOffsets ? "co64" : "stco", MP4Fixture.uint32(offsets.count)
            + offsets.flatMap { (wideOffsets ? MP4Fixture.uint32(0) : []) + MP4Fixture.uint32($0) })
        let tables = MP4Fixture.fullBox("stsd", MP4Fixture.uint32(1) + MP4Fixture.box("gpmd", MP4Fixture.zeros(8)))
            + MP4Fixture.fullBox("stts", MP4Fixture.uint32(1) + MP4Fixture.uint32(packetCount) + MP4Fixture.uint32(1000))
            + MP4Fixture.fullBox("stsc", MP4Fixture.uint32(1) + MP4Fixture.uint32(1) + MP4Fixture.uint32(samplesPerChunk) + MP4Fixture.uint32(1))
            + MP4Fixture.fullBox("stsz", MP4Fixture.uint32(fixedSize ? packets[0].count : 0) + MP4Fixture.uint32(packetCount)
                + (fixedSize ? [] : packets.flatMap { MP4Fixture.uint32($0.count) }))
            + chunks
        let metadata = MP4Fixture.box("trak", MP4Fixture.box("mdia",
            MP4Fixture.mdhd(timescale: 1000, duration: 1000 * packetCount)
                + MP4Fixture.box("minf", MP4Fixture.box("stbl", tables))))
        // Prepend another metadata track to catch stream-index assumptions.
        let movie = MP4Fixture.moov([video(1, 4096, 1344, 8), MP4Fixture.entryTrack("fdsc", handlerType: "meta", handlerName: "SOS", trackID: 5), metadata])
        return MP4Fixture.file(movie, moovAtEnd: true, mdat: MP4Fixture.box("mdat", packets.flatMap { $0 }))
    }

    /// Two one-second gpmd packets, four frames each: CORI turning about z by
    /// 5° a frame, and GRAV — world down (0, 1, 0) seen by that camera.
    static func turningFile() -> Data {
        func packet(_ index: Int) -> [UInt8] {
            let angles = (0..<4).map { Double(index * 4 + $0) * 5 * .pi / 180 }
            let cori = angles.flatMap { a in [cos(a / 2), 0, 0, sin(a / 2)].flatMap { int16($0 * 10000) } }
            let grav = angles.flatMap { a in [-sin(a), cos(a), 0].flatMap { int16($0 * 10000) } }
            let orientation = klv("SCAL", 115, 2, 1, MP4Fixture.uint16(10000)) + klv("CORI", 115, 8, 4, cori)
            let gravity = klv("SCAL", 115, 2, 1, MP4Fixture.uint16(10000)) + klv("GRAV", 115, 6, 4, grav)
            let nested = klv("STRM", 0, 1, orientation.count, orientation) + klv("STRM", 0, 1, gravity.count, gravity)
            return klv("DEVC", 0, 1, nested.count, nested)
        }
        return MP4Fixture.metadataFile(entry: "gpmd", payloads: [packet(0), packet(1)], ticks: 1000, timescale: 1000)
    }

    private static func klv(_ key: String, _ type: UInt8, _ size: Int, _ count: Int, _ value: [UInt8]) -> [UInt8] {
        Array(key.utf8) + [type, UInt8(size)] + MP4Fixture.uint16(count) + value + MP4Fixture.zeros((4 - value.count % 4) % 4)
    }

    private static func int16(_ value: Double) -> [UInt8] {
        MP4Fixture.uint16(Int(UInt16(bitPattern: Int16(value.rounded()))))
    }
}
