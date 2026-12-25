//
//  DJIColorProfileTests.swift
//  Trimly360KitTests
//
//  The colour mode a DJI camera writes in the first sample of its djmd track:
//  the only place an Osmo recording says it is D-Log M (its colour tags say
//  Rec. 709). Values measured on real files are listed in the reader's header.
//

import TrimlyMediaKitTestSupport
@_spi(Trimly360Kit) import TrimlyMediaKit
import Foundation
import Testing
@testable import Trimly360Kit

@Suite("DJI colour profile")
struct DJIColorProfileTests {
    private static let pb = Insta360Stub.self

    /// The first djmd sample: the clip header (1), then the stream (2), whose
    /// field 4 is the colour mode. `mode` nil leaves the message out; an empty
    /// one is how proto3 writes "default".
    static func header(
        schema: String = "dvtm_ac204.proto",
        product: String? = "DJI OsmoAction5 Pro",
        modeMessage: [UInt8]?
    ) -> [UInt8] {
        let clip = pb.pbStringField(1, schema) + (product.map { pb.pbStringField(10, $0) } ?? [])
        let stream = pb.pbBytesField(1, pb.pbStringField(3, "video"))
            + (modeMessage.map { pb.pbBytesField(4, $0) } ?? [])
            + pb.pbBytesField(5, pb.pbVarintField(1, 2))
        return pb.pbBytesField(1, pb.pbBytesField(1, clip)) + pb.pbBytesField(2, stream)
    }

    private static func mode(_ value: Int) -> [UInt8] { pb.pbVarintField(1, value) }

    private static func read(_ payload: [UInt8], entry: String = "djmd") throws -> DJIColorProfile? {
        try DJIColorProfile.recording(MediaDataSource(MP4Fixture.metadataFile(
            entry: entry, payloads: [payload, [8, 1]], ticks: 1001, timescale: 60000
        ))).color
    }

    @Test("each log mode is read with the camera that recorded it", arguments: [
        (2, DJIColorProfile.Curve.dLog), (19, .dLogM), (22, .dLog2),
    ])
    func logModes(value: Int, curve: DJIColorProfile.Curve) throws {
        #expect(try Self.read(Self.header(modeMessage: Self.mode(value)))
            == DJIColorProfile(camera: "DJI OsmoAction5 Pro", curve: curve))
    }

    @Test("normal, HLG and unknown modes are not log")
    func otherModes() throws {
        #expect(try Self.read(Self.header(modeMessage: [])) == nil)
        for value in [0, 1, 9, 15, 23, 400] {
            #expect(try Self.read(Self.header(modeMessage: Self.mode(value))) == nil, "mode \(value)")
        }
    }

    @Test("a camera whose schema says nothing about colour is unknown, not a guess")
    func missingField() throws {
        #expect(try Self.read(Self.header(schema: "dvtm_flip.proto", product: "DJI FLIP", modeMessage: nil)) == nil)
    }

    /// `dvtm_eagle4_wa530` keeps the field of view in field 4, where a value
    /// of 2 would read as D-Log.
    @Test("the field is only trusted in schemas known to put the colour mode there")
    func otherSchemas() throws {
        #expect(try Self.read(Self.header(schema: "dvtm_eagle4_wa530.proto", modeMessage: Self.mode(2))) == nil)
        #expect(try Self.read(Self.header(schema: "dvtm_new.proto", modeMessage: Self.mode(19))) == nil)
        for schema in ["dvtm_ac204.proto", "dvtm_ac206.proto", "dvtm_oq101.proto"] {
            #expect(try Self.read(Self.header(schema: schema, modeMessage: Self.mode(19)))?.curve == .dLogM, "\(schema)")
        }
    }

    @Test("a camera that does not name itself is known by its schema")
    func unnamedCamera() throws {
        #expect(try Self.read(Self.header(product: nil, modeMessage: Self.mode(19)))?.camera == "dvtm_ac204.proto")
        #expect(try Self.read(Self.header(product: "", modeMessage: Self.mode(19)))?.camera == "dvtm_ac204.proto")
    }

    @Test("no djmd track, a damaged sample and no movie are no profile")
    func nothingToRead() throws {
        #expect(try Self.read(Self.header(modeMessage: Self.mode(19)), entry: "gpmd") == nil)
        #expect(try Self.read([0x0A, 0xFF]) == nil)
        #expect(try DJIColorProfile.recording(MediaDataSource(Data(MP4Fixture.zeros(256)))).color == nil)
    }
}
