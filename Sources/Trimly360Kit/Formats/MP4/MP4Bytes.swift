//
//  MP4Bytes.swift
//  Trimly360Kit
//
//  Big-endian numbers and boxes in a byte array.
//

import Foundation

/// Big-endian box arithmetic shared by the readers and the writer.
nonisolated enum MP4Bytes {
    static func u32(_ bytes: [UInt8], _ offset: Int) -> UInt32 {
        UInt32(bytes[offset]) << 24 | UInt32(bytes[offset + 1]) << 16 | UInt32(bytes[offset + 2]) << 8 | UInt32(bytes[offset + 3])
    }

    static func u64(_ bytes: [UInt8], _ offset: Int) -> UInt64 {
        UInt64(u32(bytes, offset)) << 32 | UInt64(u32(bytes, offset + 4))
    }

    static func fourCC(_ bytes: [UInt8], _ offset: Int) -> String {
        String(decoding: bytes[offset..<(offset + 4)], as: Unicode.ASCII.self)
    }

    static func isPrintableType(_ bytes: [UInt8], _ offset: Int) -> Bool {
        bytes[offset..<(offset + 4)].allSatisfy { $0 >= 0x20 && $0 <= 0x7E }
    }

    static func bytes(_ value: UInt32) -> [UInt8] {
        [UInt8(value >> 24), UInt8((value >> 16) & 0xFF), UInt8((value >> 8) & 0xFF), UInt8(value & 0xFF)]
    }

    static func box(_ type: String, _ payload: [UInt8]) -> [UInt8] {
        bytes(UInt32(8 + payload.count)) + Array(type.utf8) + payload
    }

    static func fullBox(_ type: String, _ payload: [UInt8]) -> [UInt8] {
        box(type, [0, 0, 0, 0] + payload)
    }

    /// A box of a parent's payload: its type and the range of its own payload.
    struct Box {
        var type: String
        var start: Int
        var payloadStart: Int
        var end: Int
    }

    /// The boxes of `bytes` between `start` and `end`, stopping at a damaged
    /// header or size.
    static func boxes(_ bytes: [UInt8], start: Int, end: Int) -> [Box] {
        var result: [Box] = []
        var offset = start
        while offset + 8 <= end {
            var size = Int(u32(bytes, offset))
            let type = fourCC(bytes, offset + 4)
            var headerLength = 8
            if size == 1 {
                guard offset + 16 <= end else { break }
                let large = u64(bytes, offset + 8)
                guard large <= UInt64(Int.max) else { break }
                size = Int(large)
                headerLength = 16
            } else if size == 0 {
                size = end - offset
            }
            guard size >= headerLength, offset + size <= end else { break }
            result.append(Box(type: type, start: offset, payloadStart: offset + headerLength, end: offset + size))
            offset += size
        }
        return result
    }
}
