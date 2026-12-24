//
//  SyntheticMP4.swift
//  PublicAPITests
//
//  The smallest movie a caller can make by hand: one video track whose sample
//  entry may hold metadata boxes. No picture is in it.
//

import Foundation

nonisolated enum SyntheticMP4 {
    static func uint32(_ value: Int) -> Data {
        withUnsafeBytes(of: UInt32(value).bigEndian) { Data($0) }
    }

    static func box(_ type: String, _ payload: Data...) -> Data {
        let content = payload.reduce(Data(), +)
        return uint32(8 + content.count) + Data(type.utf8) + content
    }

    /// `ftyp`, `mdat`, then a `moov` with one H.264 track that has `metadata` in
    /// its sample entry.
    static func file(metadata: Data = Data()) -> Data {
        let handler = box("hdlr", Data(count: 8), Data("vide".utf8), Data(count: 13))
        let entry = box("avc1", Data(count: 78), box("avcC", Data(count: 7)), metadata)
        let table = box("stbl", box("stsd", Data(count: 4), uint32(1), entry))
        let moov = box("moov", box("trak", box("mdia", handler, box("minf", table))))
        return box("ftyp", Data("isom".utf8), Data(count: 4)) + box("mdat", Data(repeating: 7, count: 32)) + moov
    }
}
