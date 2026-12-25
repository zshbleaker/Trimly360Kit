//
//  ReframedFrameTests.swift
//  Trimly360KitTests
//
//  The shape and resolution of a reframe are open: any within bounds, stored as
//  text that says their numbers, with the three known ones of each under their
//  names. Text from a file is never trusted.
//

import Foundation
import Testing
@testable import Trimly360Kit

@Suite("Reframed frame")
struct ReframedFrameTests {
    private func decoded<Value: Decodable>(_ text: String, as type: Value.Type = Value.self) throws -> Value {
        try JSONDecoder().decode(Value.self, from: JSONEncoder().encode(text))
    }

    private func encoded(_ value: some Encodable) throws -> String {
        String(decoding: try JSONEncoder().encode(value), as: UTF8.self)
    }

    @Test("a shape is reduced, so equal shapes are equal values")
    func reduced() throws {
        let feed = try #require(ReframedAspect(width: 4, height: 5))
        let other = try #require(ReframedAspect(width: 1080, height: 1350))
        #expect(feed == other && feed.hashValue == other.hashValue)
        #expect(other.width == 4 && other.height == 5 && other.ratio == 0.8)
        #expect(ReframedAspect(width: 16, height: 9) == .landscape16x9)
        #expect(ReframedAspect(width: 3840, height: 2160) == .landscape16x9)
        #expect(ReframedAspect(width: 2160, height: 3840) == .portrait9x16)
        #expect(ReframedAspect(width: 7, height: 7) == .square)
        #expect(ReframedAspect(width: Int.max, height: Int.max) == .square, "reducing does not overflow")
    }

    @Test("a shape lies between 1:4 and 4:1, with reduced numbers up to 10 000", arguments: [
        (4, 1), (1, 4), (400, 100), (10_000, 9999), (7680, 4320), (8192, 4320),
    ])
    func within(width: Int, height: Int) {
        #expect(ReframedAspect(width: width, height: height) != nil)
    }

    @Test("a shape outside of the bounds is no shape", arguments: [
        (0, 1), (1, 0), (0, 0), (-16, 9), (16, -9), (-16, -9), (401, 100), (100, 401), (5, 1), (10_001, 10_000),
        (Int.max, 1), (1, Int.max), (Int.min, Int.min), (Int.max, Int.max - 1),
    ])
    func outside(width: Int, height: Int) {
        #expect(ReframedAspect(width: width, height: height) == nil)
    }

    @Test("a resolution is an even long edge from 64 to 8192")
    func longEdges() throws {
        #expect(ReframedResolution(longEdge: 1920) == .hd1080)
        #expect(ReframedResolution(longEdge: 2560) == .qhd1440)
        #expect(ReframedResolution(longEdge: 3840) == .uhd2160)
        #expect([64, 1350, 8192].compactMap(ReframedResolution.init(longEdge:)).map(\.longEdge) == [64, 1350, 8192])
        for edge in [Int.min, -1920, 0, 2, 62, 63, 65, 1351, 8193, 8194, Int.max] {
            #expect(ReframedResolution(longEdge: edge) == nil, "\(edge)")
        }
    }

    @Test("the text of a shape that has no name says its numbers")
    func shapeText() throws {
        let feed = try #require(ReframedAspect(width: 8, height: 10))
        #expect(try encoded(feed) == #""4x5""# && feed.rawValue == "4x5")
        #expect(try decoded("4x5") == feed)
        #expect(try decoded("1080x1350") == feed)
        #expect(try decoded("16x9") == ReframedAspect.landscape16x9)
        #expect(try decoded("9x16") == ReframedAspect.portrait9x16)
        #expect(try decoded("1x1") == ReframedAspect.square)
        #expect(try encoded(ReframedAspect.landscape16x9) == #""landscape16x9""#)
        #expect(try encoded(ReframedAspect.portrait9x16) == #""portrait9x16""#)
        #expect(try encoded(ReframedAspect.square) == #""square""#)
    }

    @Test("the text of a resolution that has no name is its long edge")
    func resolutionText() throws {
        let tall = try #require(ReframedResolution(longEdge: 1350))
        #expect(try encoded(tall) == #""1350""# && tall.rawValue == "1350")
        #expect(try decoded("1350") == tall)
        #expect(try decoded("1920") == ReframedResolution.hd1080)
        #expect(try encoded(ReframedResolution.qhd1440) == #""qhd1440""#)
    }

    @Test("any other text of a shape is refused", arguments: [
        "", "x", "4x", "x5", "4x5x6", "4:5", "4X5", " 4x5", "4x5 ", "+4x5", "-4x5", "4x-5", "4.0x5", "04x5", "0x5", "4x0",
        "5x1", "1x5", "10001x10000", "99999999999999999999999x1", "٤x٥", "Square", "landscape", "cinema",
    ])
    func refusedShapes(text: String) {
        #expect(ReframedAspect(rawValue: text) == nil)
        #expect(throws: DecodingError.self) { try decoded(text, as: ReframedAspect.self) }
    }

    @Test("any other text of a resolution is refused", arguments: [
        "", "0", "2", "63", "65", "1351", "8194", "-1920", "+1920", "01920", "1920.0", " 1920", "1920p",
        "99999999999999999999999", "HD1080", "hd720",
    ])
    func refusedResolutions(text: String) {
        #expect(ReframedResolution(rawValue: text) == nil)
        #expect(throws: DecodingError.self) { try decoded(text, as: ReframedResolution.self) }
    }

    @Test("a mode with a frame of its own round-trips, and one out of bounds does not decode")
    func modes() throws {
        let mode = SphericalExportMode.reframed(
            aspect: try #require(ReframedAspect(width: 4, height: 5)),
            resolution: try #require(ReframedResolution(longEdge: 1350))
        )
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        let stored = #"{"reframed":{"aspect":"4x5","resolution":"1350"}}"#
        #expect(String(decoding: try encoder.encode(mode), as: UTF8.self) == stored)
        #expect(try JSONDecoder().decode(SphericalExportMode.self, from: Data(stored.utf8)) == mode)
        #expect(mode.exportRenderSize == RenderSize(width: 1080, height: 1350))
        for bad in [#"{"reframed":{"aspect":"0x0"}}"#, #"{"reframed":{"aspect":"4x5","resolution":"0"}}"#,
                    #"{"reframed":{"aspect":{"width":4,"height":5}}}"#, #"{"reframed":{"aspect":"4x5","resolution":1350}}"#] {
            #expect(throws: DecodingError.self) { try JSONDecoder().decode(SphericalExportMode.self, from: Data(bad.utf8)) }
        }
    }

    @Test("the widest and the narrowest frame render even sizes")
    func sizesAtTheBounds() throws {
        let wide = SphericalExportMode.reframed(aspect: try #require(ReframedAspect(width: 4, height: 1)))
        let tall = SphericalExportMode.reframed(aspect: try #require(ReframedAspect(width: 1, height: 4)))
        #expect(wide.renderSize(longEdgeLimit: 3840) == RenderSize(width: 3840, height: 960))
        #expect(tall.renderSize(longEdgeLimit: 64) == RenderSize(width: 16, height: 64))
        #expect(wide.viewportTangentScale == 2.25 && tall.viewportTangentScale == 0.140625)
    }

    @Test("a resolution is chosen from the caller's list, in any order")
    func chosenFromAList() throws {
        let small = try #require(ReframedResolution(longEdge: 960))
        let large = try #require(ReframedResolution(longEdge: 5120))
        let mode = SphericalExportMode.reframed(aspect: .landscape16x9)
        let list: [ReframedResolution] = [large, small, .hd1080]
        func chosen(_ width: Int) -> SphericalExportMode { mode.resolvingResolution(sphereWidth: width, among: list) }
        #expect(chosen(2048) == .reframed(aspect: .landscape16x9, resolution: small))
        #expect(chosen(5376) == .reframed(aspect: .landscape16x9, resolution: .hd1080))
        #expect(chosen(11520) == .reframed(aspect: .landscape16x9, resolution: large))
        #expect(chosen(100_000) == .reframed(aspect: .landscape16x9, resolution: large), "none holds it: the largest")
        #expect(chosen(0) == .reframed(aspect: .landscape16x9, resolution: large), "unknown: the largest")
        #expect(mode.resolvingResolution(sphereWidth: 7680, among: []) == mode)
    }
}
