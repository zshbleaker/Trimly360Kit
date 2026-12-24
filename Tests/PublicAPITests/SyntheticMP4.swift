//
//  SyntheticMP4.swift
//  PublicAPITests
//
//  The smallest movie a caller can make by hand and AVFoundation still opens:
//  video tracks with one sample each, whose sample entry may hold metadata
//  boxes. No picture is in it.
//

import Foundation

nonisolated enum SyntheticMP4 {
    static func uint32(_ value: Int) -> Data {
        withUnsafeBytes(of: UInt32(value).bigEndian) { Data($0) }
    }

    static func uint16(_ value: Int) -> Data {
        withUnsafeBytes(of: UInt16(value).bigEndian) { Data($0) }
    }

    static func box(_ type: String, _ payload: Data...) -> Data {
        let content = payload.reduce(Data(), +)
        return uint32(8 + content.count) + Data(type.utf8) + content
    }

    /// `ftyp`, `mdat`, then a `moov` with one H.264 track that has `metadata` in
    /// its sample entry.
    static func file(metadata: Data = Data()) -> Data {
        file(tracks: [track(id: 1, width: 3840, height: 1920, metadata: metadata)])
    }

    /// The same with any tracks.
    static func file(tracks: [Data]) -> Data {
        let header = box("mvhd", Data(count: 12), uint32(1000), uint32(1000), Data(count: 80))
        let moov = box("moov", tracks.reduce(header, +))
        return box("ftyp", Data("isom".utf8), Data(count: 4), Data("isom".utf8)) + box("mdat", Data(repeating: 7, count: 32)) + moov
    }

    static func track(id: Int, width: Int, height: Int, metadata: Data = Data()) -> Data {
        let size = uint16(width) + uint16(height)
        let fields = Data(count: 6) + uint16(1) + Data(count: 16) + size + Data(count: 48) + Data([0xFF, 0xFF])
        let entry = box("avc1", fields, box("avcC", Data(count: 7)), metadata)
        let one = uint32(1)
        let table = box(
            "stbl",
            box("stsd", Data(count: 4), one, entry),
            box("stts", Data(count: 4), one, one, uint32(1000)),
            box("stsc", Data(count: 4), one, one, one, one),
            box("stsz", Data(count: 4), uint32(16), one),
            box("stco", Data(count: 4), one, uint32(28))
        )
        let handler = box("hdlr", Data(count: 8), Data("vide".utf8), Data(count: 13))
        let time = box("mdhd", Data(count: 12), uint32(1000), uint32(1000), Data(count: 4))
        let media = box("mdia", time, handler, box("minf", box("vmhd", Data(count: 12)), table))
        return box("trak", box("tkhd", Data([0, 0, 0, 3]), Data(count: 8), uint32(id), Data(count: 68)), media)
    }
}
