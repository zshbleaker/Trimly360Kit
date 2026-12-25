//
//  ProtobufWireReader.swift
//  TrimlyMediaKit
//
//  The protobuf wire format, read without a schema: the metadata of an
//  Insta360 trailer and the records of the camd box of a DJI Osmo 360 file
//  are protobuf messages whose field numbers the parsers know, and nothing
//  else of protobuf is needed to read them. Ported from raw360-formats
//  `lib/src/protobuf_reader.dart` (MIT, see THIRD_PARTY_NOTICES.md).
//

import Foundation

package nonisolated enum ProtobufError: Error, Equatable, Sendable {
    case truncatedVarint
    case varintTooLong
    case truncatedField
    case unsupportedWireType(Int)
}

/// A field of a protobuf message: its number, its wire type, and its value:
/// the integer of a varint, the bytes of the other wire types (8 for a 64-bit
/// field, 4 for a 32-bit one).
package nonisolated struct ProtoField: Sendable {
    package static let varint = 0
    package static let fixed64 = 1
    package static let lengthDelimited = 2
    package static let fixed32 = 5

    package let number: Int
    package let wireType: Int
    /// Value of a varint; a negative int32 or int64 reads as its two's
    /// complement, as protobuf writes it.
    package let integer: UInt64
    /// Payload of the wire types 1, 2 and 5.
    package let bytes: Data?

    package var isLengthDelimited: Bool { wireType == Self.lengthDelimited }

    /// The UTF-8 text of a length-delimited field (lossy), nil for another wire type.
    package var string: String? {
        guard wireType == Self.lengthDelimited, let bytes else { return nil }
        return String(decoding: bytes, as: UTF8.self)
    }

    /// The float of a 32-bit field, nil for another wire type.
    package var float32: Double? {
        guard wireType == Self.fixed32, let bytes, bytes.count == 4 else { return nil }
        return Double(Float(bitPattern: UInt32(littleEndian: bytes.withUnsafeBytes { $0.loadUnaligned(as: UInt32.self) })))
    }

    /// The value as a number whatever its encoding: a varint, a float or a double.
    package var asDouble: Double? {
        switch wireType {
        case Self.varint:
            return Double(integer)
        case Self.fixed32:
            return float32
        case Self.fixed64:
            guard let bytes, bytes.count == 8 else { return nil }
            return Double(bitPattern: UInt64(littleEndian: bytes.withUnsafeBytes { $0.loadUnaligned(as: UInt64.self) }))
        default:
            return nil
        }
    }
}

package nonisolated enum ProtobufWireReader {
    /// The fields of the protobuf message `data`, in their order. A truncated
    /// field, or a group (wire types 3 and 4, long deprecated and not in these
    /// messages), ends the message with an error.
    package static func fields(_ data: Data) throws -> [ProtoField] {
        var fields: [ProtoField] = []
        try scan(data) { fields.append($0) }
        return fields
    }

    /// The fields of the message, stopping silently at the first damaged one:
    /// a record cut by the end of the bytes read keeps the fields before it.
    package static func lenientFields(_ data: Data) -> [ProtoField] {
        var fields: [ProtoField] = []
        _ = try? scan(data) { fields.append($0) }
        return fields
    }

    /// The payload of the first length-delimited field at each step of `path`
    /// from the message `data` ([2, 6] is the calibration message of the
    /// config of a DJI camd box); nil when a step is missing. A damaged
    /// message has no further field to give.
    package static func path(_ data: Data, _ path: [Int]) -> Data? {
        var message = data
        for number in path {
            guard let next = lenientFields(message).first(where: { $0.number == number && $0.isLengthDelimited })?.bytes else {
                return nil
            }
            message = next
        }
        return message
    }

    /// The little-endian floats packed in the payload of a length-delimited
    /// field; trailing bytes that make no whole float are left out.
    package static func packedFloats(_ data: Data) -> [Double] {
        data.withUnsafeBytes { raw in
            stride(from: 0, to: raw.count - raw.count % 4, by: 4).map {
                Double(Float(bitPattern: UInt32(littleEndian: raw.loadUnaligned(fromByteOffset: $0, as: UInt32.self))))
            }
        }
    }

    /// Hands each field to `visit` as it is read, so a lenient caller keeps
    /// the fields before the damage.
    private static func scan(_ data: Data, _ visit: (ProtoField) -> Void) throws {
        try data.withUnsafeBytes { (raw: UnsafeRawBufferPointer) in
            var offset = 0
            let count = raw.count

            func varint() throws -> UInt64 {
                var value: UInt64 = 0
                var shift: UInt64 = 0
                while shift < 64 {
                    guard offset < count else { throw ProtobufError.truncatedVarint }
                    let byte = raw[offset]
                    offset += 1
                    value |= UInt64(byte & 0x7F) << shift
                    if byte & 0x80 == 0 { return value }
                    shift += 7
                }
                throw ProtobufError.varintTooLong
            }

            func take(_ length: Int) throws -> Data {
                guard length >= 0, length <= count - offset else { throw ProtobufError.truncatedField }
                let field = Data(raw[offset..<(offset + length)])
                offset += length
                return field
            }

            while offset < count {
                let key = try varint()
                let number = Int(key >> 3)
                let wireType = Int(key & 7)
                switch wireType {
                case ProtoField.varint:
                    visit(ProtoField(number: number, wireType: wireType, integer: try varint(), bytes: nil))
                case ProtoField.fixed64:
                    visit(ProtoField(number: number, wireType: wireType, integer: 0, bytes: try take(8)))
                case ProtoField.lengthDelimited:
                    let length = try varint()
                    guard length <= UInt64(Int.max) else { throw ProtobufError.truncatedField }
                    visit(ProtoField(number: number, wireType: wireType, integer: 0, bytes: try take(Int(length))))
                case ProtoField.fixed32:
                    visit(ProtoField(number: number, wireType: wireType, integer: 0, bytes: try take(4)))
                default:
                    throw ProtobufError.unsupportedWireType(wireType)
                }
            }
        }
    }
}
