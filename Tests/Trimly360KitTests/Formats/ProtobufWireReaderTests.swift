//
//  ProtobufWireReaderTests.swift
//  Trimly360KitTests
//
//  The schema-less protobuf reader under the Insta360 and DJI parsers: wire
//  types, lenient reading of a cut message, paths and packed floats.
//

import TrimlyMediaKitTestSupport
@_spi(Trimly360Kit) import TrimlyMediaKit
import Foundation
import Testing
@testable import Trimly360Kit

@Suite("Protobuf wire reader")
struct ProtobufWireReaderTests {
    typealias S = Insta360Stub

    @Test("reads varints, fixed sizes and length-delimited fields in order")
    func fields() throws {
        let message = S.pbVarintField(1, 300) + S.pbFloatField(2, 1.5) + S.pbDoubleField(3, -2.25)
            + S.pbStringField(4, "héllo") + S.pbVarintField(5, -1)
        let fields = try ProtobufWireReader.fields(Data(message))
        #expect(fields.map(\.number) == [1, 2, 3, 4, 5])
        #expect(fields.map(\.wireType) == [0, 5, 1, 2, 0])
        #expect(fields[0].integer == 300)
        #expect(fields[1].float32 == 1.5 && fields[1].asDouble == 1.5)
        #expect(fields[2].asDouble == -2.25)
        #expect(fields[3].string == "héllo" && fields[3].asDouble == nil)
        #expect(fields[4].integer == UInt64.max, "a negative varint reads as its two's complement")
        #expect(fields[4].asDouble == Double(UInt64.max))
    }

    @Test("a truncated field, a varint too long or a group ends the message with an error")
    func damage() throws {
        #expect(throws: ProtobufError.self) { try ProtobufWireReader.fields(Data(S.pbKey(1, 2) + [5, 1, 2])) }
        #expect(throws: ProtobufError.self) { try ProtobufWireReader.fields(Data(S.pbKey(1, 0) + [UInt8](repeating: 0x80, count: 11))) }
        #expect(throws: ProtobufError.self) { try ProtobufWireReader.fields(Data(S.pbKey(1, 3))) }
        #expect(throws: ProtobufError.self) { try ProtobufWireReader.fields(Data(S.pbKey(1, 5) + [1, 2])) }
        let empty = try ProtobufWireReader.fields(Data())
        #expect(empty.isEmpty)
    }

    @Test("lenient reading keeps the fields before the damage")
    func lenient() {
        let cut = S.pbVarintField(1, 7) + S.pbStringField(2, "ok") + Array(S.pbStringField(3, "cut short").prefix(4))
        let fields = ProtobufWireReader.lenientFields(Data(cut))
        #expect(fields.map(\.number) == [1, 2])
        #expect(fields[1].string == "ok")
    }

    @Test("a path takes the first length-delimited field at each step")
    func path() {
        let inner = S.pbVarintField(1, 1) + S.pbStringField(6, "deep")
        let message = S.pbVarintField(2, 5) + S.pbBytesField(2, S.pbBytesField(6, inner)) + S.pbBytesField(2, [])
        let found = ProtobufWireReader.path(Data(message), [2, 6])
        #expect(found.map { Array($0) } == inner)
        #expect(ProtobufWireReader.path(Data(message), [2, 7]) == nil)
        #expect(ProtobufWireReader.path(Data(message), []).map { Array($0) } == message)
        // A damaged step gives nothing further
        #expect(ProtobufWireReader.path(Data(S.pbBytesField(2, [0x08])), [2, 1]) == nil)
    }

    @Test("packed floats leave out trailing bytes that make no whole float")
    func packedFloats() {
        let bytes = S.f32le(1.5) + S.f32le(-2) + [1, 2, 3]
        #expect(ProtobufWireReader.packedFloats(Data(bytes)) == [1.5, -2])
        #expect(ProtobufWireReader.packedFloats(Data()).isEmpty)
    }

    @Test("Data slices with a non-zero start index read the same")
    func slices() throws {
        let message = Data([0xAA, 0xBB] + S.pbVarintField(1, 42) + S.pbStringField(2, "x"))
        let slice = message[2...]
        let fields = try ProtobufWireReader.fields(slice)
        #expect(fields.count == 2 && fields[0].integer == 42 && fields[1].string == "x")
    }
}
