//
//  MP4Fixture.swift
//  Trimly360KitTests
//
//  A tiny MP4 box builder for the Spherical tests: a box is its 32-bit size,
//  its type, then its payload, child boxes included. Ported from
//  raw360-formats `test/fixtures/mp4_builder.dart` (MIT, see
//  THIRD_PARTY_NOTICES.md). No real video belongs in the repository: these
//  files have the moov structure of the cameras and zero-filled media data.
//

import Foundation

nonisolated enum MP4Fixture {
    static func uint32(_ value: Int) -> [UInt8] {
        let v = UInt32(truncatingIfNeeded: value)
        return [UInt8(v >> 24), UInt8((v >> 16) & 0xFF), UInt8((v >> 8) & 0xFF), UInt8(v & 0xFF)]
    }

    static func uint16(_ value: Int) -> [UInt8] {
        [UInt8((value >> 8) & 0xFF), UInt8(value & 0xFF)]
    }

    static func box(_ type: String, _ payload: [UInt8] = []) -> [UInt8] {
        uint32(8 + payload.count) + Array(type.utf8) + payload
    }

    /// A box with a 64-bit size (size 1, then the largesize).
    static func largeBox(_ type: String, _ payload: [UInt8]) -> [UInt8] {
        uint32(1) + Array(type.utf8) + uint32(0) + uint32(16 + payload.count) + payload
    }

    /// Version 0 and no flags, then the payload.
    static func fullBox(_ type: String, _ payload: [UInt8] = []) -> [UInt8] {
        box(type, [0, 0, 0, 0] + payload)
    }

    static func zeros(_ count: Int) -> [UInt8] { [UInt8](repeating: 0, count: count) }

    static func st3d(stereoMode: Int) -> [UInt8] { fullBox("st3d", [UInt8(stereoMode)]) }

    /// An equirectangular projection cropped by the given fractions of the
    /// frame, in 0.32 fixed point.
    static func sv3dEquirectangular(top: Double = 0, bottom: Double = 0, left: Double = 0, right: Double = 0) -> [UInt8] {
        func fixed(_ fraction: Double) -> Int {
            Int(min(max((fraction * 4_294_967_296).rounded(), 0), 4_294_967_295))
        }
        return box("sv3d", fullBox("svhd", Array("Spherical Metadata Tool".utf8) + [0])
            + box("proj", fullBox("prhd", zeros(12))
                + fullBox("equi", uint32(fixed(top)) + uint32(fixed(bottom)) + uint32(fixed(left)) + uint32(fixed(right)))))
    }

    static func sv3dProjection(_ projection: [UInt8]) -> [UInt8] {
        box("sv3d", fullBox("svhd", [0]) + box("proj", fullBox("prhd", zeros(12)) + projection))
    }

    /// A mesh projection, as VR180 cameras write it: a CRC, the encoding, then the meshes.
    static func mshp() -> [UInt8] {
        fullBox("mshp", uint32(0x1234_5678) + Array("raw ".utf8) + zeros(32))
    }

    /// The fields of a visual sample entry before its child boxes, the frame
    /// width and height among zeros.
    static func visualSampleEntryFields(width: Int = 0, height: Int = 0) -> [UInt8] {
        zeros(24) + uint16(width) + uint16(height) + zeros(50)
    }

    static func sampleDescription(_ codec: String, _ children: [[UInt8]], width: Int = 0, height: Int = 0) -> [UInt8] {
        fullBox("stsd", uint32(1) + box(codec, visualSampleEntryFields(width: width, height: height) + children.flatMap { $0 }))
    }

    static func mdhd(timescale: Int = 0, duration: Int = 0) -> [UInt8] {
        fullBox("mdhd", zeros(8) + uint32(timescale) + uint32(duration) + zeros(4))
    }

    static func mvhd(timescale: Int = 0, duration: Int = 0) -> [UInt8] {
        fullBox("mvhd", zeros(8) + uint32(timescale) + uint32(duration) + zeros(80))
    }

    /// The track header: version 0, the track_ID at offset 12 of its content.
    static func tkhd(trackID: Int = 0) -> [UInt8] {
        box("tkhd", zeros(12) + uint32(trackID) + zeros(68))
    }

    /// The handler of a track: `type` (4 zero bytes when nil), then `name` NUL
    /// terminated, or counted as QuickTime writes it (length byte first).
    static func hdlr(_ type: String?, name: String = "", counted: Bool = false) -> [UInt8] {
        let nameBytes = Array(name.utf8)
        return fullBox("hdlr", zeros(4) + (type.map { Array($0.utf8) } ?? zeros(4)) + zeros(12)
            + (counted ? [UInt8(nameBytes.count)] : []) + nameBytes + [0])
    }

    static func stts(_ entries: [(count: Int, duration: Int)]) -> [UInt8] {
        fullBox("stts", uint32(entries.count) + entries.flatMap { uint32($0.count) + uint32($0.duration) })
    }

    static func track(
        _ sampleDescription: [UInt8],
        timescale: Int = 0,
        timeToSample: [(count: Int, duration: Int)] = [],
        trackID: Int = 0,
        handlerType: String? = nil,
        handlerName: String = "",
        countedHandlerName: Bool = false,
        durationTicks: Int = 0
    ) -> [UInt8] {
        box("trak", tkhd(trackID: trackID)
            + box("mdia", mdhd(timescale: timescale, duration: durationTicks)
                + hdlr(handlerType, name: handlerName, counted: countedHandlerName)
                + box("minf", fullBox("vmhd", zeros(8))
                    + box("dinf", box("dref", zeros(8)))
                    + box("stbl", sampleDescription + stts(timeToSample) + fullBox("stsz", zeros(400))))))
    }

    /// An HEVC decoder configuration (hvcC): version 1, profile, flags,
    /// constraint bytes and level, then the chroma / bit depth bytes.
    static func hvcC(profile: Int = 1, highTier: Bool = false, flags: Int = 0x6000_0000, level: Int = 153, bitDepth: Int = 8) -> [UInt8] {
        let depth = UInt8(0xF8 | (bitDepth - 8))
        return box("hvcC", [1, UInt8((highTier ? 0x20 : 0) | profile)] + uint32(flags) + [0x90] + zeros(5)
            + [UInt8(level)] + zeros(3) + [0xFD, depth, depth] + zeros(3) + [0])
    }

    static func videoTrack(
        _ children: [[UInt8]],
        codec: String = "hvc1",
        width: Int = 0,
        height: Int = 0,
        config: [UInt8]? = nil,
        timescale: Int = 0,
        timeToSample: [(count: Int, duration: Int)] = [],
        trackID: Int = 0,
        handlerType: String? = nil,
        handlerName: String = "",
        countedHandlerName: Bool = false,
        durationTicks: Int = 0
    ) -> [UInt8] {
        track(
            sampleDescription(codec, [config ?? box("hvcC", zeros(30))] + children, width: width, height: height),
            timescale: timescale,
            timeToSample: timeToSample,
            trackID: trackID,
            handlerType: handlerType,
            handlerName: handlerName,
            countedHandlerName: countedHandlerName,
            durationTicks: durationTicks
        )
    }

    static func audioTrack(trackID: Int = 0, handlerType: String? = nil, handlerName: String = "", countedHandlerName: Bool = false) -> [UInt8] {
        track(
            fullBox("stsd", uint32(1) + box("mp4a", zeros(28))),
            trackID: trackID,
            handlerType: handlerType,
            handlerName: handlerName,
            countedHandlerName: countedHandlerName
        )
    }

    /// A track of one sample entry of `entryType` and the given handler (the
    /// timecode, GPMF and ambisonic tracks of a GoPro, the djmd / dbgi tracks
    /// of a DJI).
    static func entryTrack(_ entryType: String, handlerType: String, handlerName: String, trackID: Int, counted: Bool = false) -> [UInt8] {
        track(
            fullBox("stsd", uint32(1) + box(entryType, zeros(28))),
            trackID: trackID,
            handlerType: handlerType,
            handlerName: handlerName,
            countedHandlerName: counted
        )
    }

    /// A timed-metadata track of one sample entry `entryType` whose stbl holds
    /// `bulk` bytes of padding after the sample description: what a long
    /// recording's tables weigh, with nothing to decode in them.
    static func paddedMetadataTrack(_ entryType: String, bulk: Int, trackID: Int = 0) -> [UInt8] {
        box("trak", tkhd(trackID: trackID)
            + box("mdia", mdhd(timescale: 1000, duration: 0) + hdlr("meta")
                + box("minf", box("stbl", fullBox("stsd", uint32(1) + box(entryType, zeros(8))) + box("free", zeros(bulk))))))
    }

    static func moov(_ tracks: [[UInt8]], mvhd: [UInt8]? = nil) -> [UInt8] {
        box("moov", (mvhd ?? fullBox("mvhd", zeros(96))) + tracks.flatMap { $0 } + box("udta", box("meta", zeros(20))))
    }

    static let ftyp = box("ftyp", Array("isom".utf8) + zeros(4) + Array("isomiso2mp41".utf8))

    /// An MP4 file: ftyp, then the moov box before or after the media data,
    /// then `trailing` bytes (a camd box, an Insta360 trailer).
    static func file(_ moov: [UInt8], moovAtEnd: Bool = false, mdat: [UInt8]? = nil, trailing: [UInt8] = []) -> Data {
        let media = mdat ?? box("mdat", zeros(4096))
        return Data(ftyp + (moovAtEnd ? [] : moov) + media + (moovAtEnd ? moov : []) + trailing)
    }

    /// An MP4 whose one metadata track has sample entry `entry` and the
    /// samples `payloads`, each `ticks` long at `timescale`, one per chunk;
    /// a video track sits before it, so the reader must find it by its entry.
    static func metadataFile(entry: String, payloads: [[UInt8]], ticks: Int, timescale: Int, trailing: [UInt8] = []) -> Data {
        let start = ftyp.count + 8
        var offsets: [Int] = []
        var position = start
        for payload in payloads {
            offsets.append(position)
            position += payload.count
        }
        let tables = fullBox("stsd", uint32(1) + box(entry, zeros(8)))
            + fullBox("stts", uint32(1) + uint32(payloads.count) + uint32(ticks))
            + fullBox("stsc", uint32(1) + uint32(1) + uint32(1) + uint32(1))
            + fullBox("stsz", uint32(0) + uint32(payloads.count)
                + payloads.flatMap { uint32($0.count) })
            + fullBox("stco", uint32(offsets.count) + offsets.flatMap { uint32($0) })
        let track = box("trak", box("mdia",
            mdhd(timescale: timescale, duration: ticks * payloads.count)
                + box("minf", box("stbl", tables))))
        let moov = moov([videoTrack([], width: 64, height: 64, trackID: 1, handlerType: "vide"), track])
        return file(moov, moovAtEnd: true, mdat: box("mdat", payloads.flatMap { $0 }), trailing: trailing)
    }
}
