//
//  Insta360ColorProfileTests.swift
//  Trimly360KitTests
//
//  The colour mode an Insta360 camera writes in the metadata record of its
//  trailer: the only place an I-Log recording says so (its colour tags say
//  Rec. 709). Values measured on real files are listed in the reader's header.
//

import TrimlyMediaKitTestSupport
@_spi(Trimly360Kit) import TrimlyMediaKit
import Foundation
import Testing
@testable import Trimly360Kit

@Suite("Insta360 colour profile")
struct Insta360ColorProfileTests {
    private static let pb = Insta360Stub.self

    private static func metadata(
        model: String? = pb.x5Model, gamma: [String] = [], colorMode: [Int] = []
    ) -> [UInt8] {
        pb.pbStringField(1, "IAXFB2501ABCDE")
            + (model.map { pb.pbStringField(2, $0) } ?? [])
            + pb.pbStringField(3, "v1.2.3_build1")
            + gamma.flatMap { pb.pbStringField(22, $0) }
            + pb.pbVarintField(205, 1)
            + colorMode.flatMap { pb.pbBytesField(212, pb.pbVarintField(1, 2) + pb.pbVarintField(8, $0)) }
    }

    private static func read(_ metadata: [UInt8]) throws -> Insta360ColorProfile? {
        try Insta360ColorProfile.recording(MediaDataSource(Data(MP4Fixture.zeros(64) + pb.indexedTail(metadata: metadata)))).color
    }

    @Test("I-Log is read with the camera that recorded it, from either trailer layout")
    func iLog() throws {
        let metadata = Self.metadata(gamma: ["I_Log"])
        #expect(try Self.read(metadata) == Insta360ColorProfile(camera: "Insta360 X5"))
        let walked = Self.pb.file([Self.pb.record(1, metadata, format: 1), Self.pb.record(2, [1, 2, 3])])
        #expect(try Insta360ColorProfile.recording(MediaDataSource(walked)).color == Insta360ColorProfile(camera: "Insta360 X5"))
        #expect(try Self.read(Self.metadata(model: "Insta360 GO Ultra", gamma: ["I_Log\0\0"]))?.camera == "Insta360 GO Ultra")
    }

    /// `log` is the ONE R's older LOG, another curve than I-Log.
    @Test("every other mode, known or not, is not I-Log", arguments: [
        "standard", "Dolby_Vision", "linear", "vivid", "log", "ILOG2", "",
    ])
    func otherModes(gamma: String) throws {
        #expect(try Self.read(Self.metadata(gamma: [gamma])) == nil)
    }

    @Test("the capture colour mode says it too, for a camera that leaves the string out")
    func captureColorMode() throws {
        #expect(try Self.read(Self.metadata(colorMode: [2]))?.camera == "Insta360 X5")
        #expect(try Self.read(Self.metadata(gamma: ["I_Log"], colorMode: [2])) != nil)
        // 0 is "unknown": it says nothing against the string.
        #expect(try Self.read(Self.metadata(gamma: ["I_Log"], colorMode: [0])) != nil)
        for value in [0, 1, 3, 4, 300] {
            #expect(try Self.read(Self.metadata(colorMode: [value])) == nil, "mode \(value)")
        }
    }

    @Test("statements that disagree are unknown, not a guess")
    func disagreement() throws {
        #expect(try Self.read(Self.metadata(gamma: ["standard"], colorMode: [2])) == nil)
        #expect(try Self.read(Self.metadata(gamma: ["I_Log"], colorMode: [1])) == nil)
        #expect(try Self.read(Self.metadata(gamma: ["I_Log", "standard"])) == nil)
        #expect(try Self.read(Self.metadata(gamma: ["I_Log"], colorMode: [2, 3])) == nil)
    }

    /// Insta360's LUTs differ per camera, so a log without a camera is no use.
    @Test("no mode, or no camera name, is no profile")
    func missingFields() throws {
        #expect(try Self.read(Self.metadata()) == nil)
        #expect(try Self.read(Self.metadata(model: nil, gamma: ["I_Log"])) == nil)
        #expect(try Self.read(Self.metadata(model: "", gamma: ["I_Log"])) == nil)
    }

    @Test("a mode of the wrong wire type is ignored")
    func wrongWireType() throws {
        let name = Self.pb.pbStringField(2, Self.pb.x5Model)
        #expect(try Self.read(name + Self.pb.pbVarintField(22, 2)) == nil)
        #expect(try Self.read(name + Self.pb.pbVarintField(212, 2)) == nil)
        #expect(try Self.read(name + Self.pb.pbBytesField(212, Self.pb.pbStringField(8, "2"))) == nil)
    }

    @Test("a file without the trailer costs its tail and nothing else")
    func noTrailer() throws {
        let source = CountingSource(data: Data(MP4Fixture.zeros(512 * 1024)))
        #expect(try Insta360ColorProfile.recording(source).color == nil)
        #expect(source.reads.value == [Self.tailBytes])
        #expect(try Insta360ColorProfile.recording(MediaDataSource(Data())).color == nil)
    }

    @Test("a damaged metadata record is no profile")
    func damaged() throws {
        let metadata = Self.metadata(gamma: ["I_Log"])
        let badFooter = Data(Self.pb.indexedTail(metadata: metadata, badMetadataFooter: true))
        #expect(try Insta360ColorProfile.recording(MediaDataSource(badFooter)).color == nil)
        #expect(try Self.read([0x12, 0xFF]) == nil)
        // Cut before the mode.
        #expect(try Self.read(Array(Self.metadata(gamma: ["I_Log"]).prefix(30))) == nil)
    }

    private static let tailBytes = 64 * 1024

    private nonisolated final class Reads: @unchecked Sendable { var value: [Int] = [] }

    private nonisolated struct CountingSource: MediaByteSource {
        let data: Data
        let reads = Reads()
        var length: Int64 { Int64(data.count) }
        func read(at offset: Int64, count: Int) throws -> Data {
            reads.value.append(count)
            return try MediaDataSource(data).read(at: offset, count: count)
        }
    }
}
