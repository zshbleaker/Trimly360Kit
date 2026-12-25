//
//  GoProColorProfileTests.swift
//  Trimly360KitTests
//
//  The colour setting in the `GPMF` atom of a GoPro's user data: a "Global
//  Settings" device (`DVID` 1) with the camera (`MINF`) and the Protune colour
//  (`PTCL`). The non-log fixtures copy the shape of a HERO9 and a MAX file.
//

import TrimlyMediaKitTestSupport
@_spi(Trimly360Kit) import TrimlyMediaKit
import Foundation
import Testing
@testable import Trimly360Kit

@Suite("GoPro colour profile")
struct GoProColorProfileTests {
    private static func klv(_ key: String, _ type: Character, size: Int = 1, _ value: [UInt8]) -> [UInt8] {
        Array(key.utf8) + [type == "\0" ? 0 : type.asciiValue!, UInt8(size)] + MP4Fixture.uint16(value.count / size)
            + value + MP4Fixture.zeros((4 - value.count % 4) % 4)
    }

    private static func device(_ entries: [[UInt8]]) -> [UInt8] {
        let body = entries.flatMap { $0 }
        // A container's size field is one byte, so its length is counted in 1s.
        return klv("DEVC", "\0", body)
    }

    private static func text(_ key: String, _ value: String, padding: Int = 0) -> [UInt8] {
        klv(key, "c", Array(value.utf8) + MP4Fixture.zeros(padding))
    }

    static func settings(
        camera: String? = "MAX2", color: String?, serial: String? = nil, id: [UInt8] = MP4Fixture.uint32(1)
    ) -> [UInt8] {
        device([
            klv("DVID", "L", size: 4, id), text("DVNM", "Global Settings"), klv("VERS", "B", [8, 1, 2]),
            serial.map { text("CASN", $0, padding: 1) } ?? [],
            camera.map { text("MINF", $0, padding: max(0, 30 - $0.utf8.count)) } ?? [],
            text("PRTN", "Y"), color.map { text("PTCL", $0, padding: 2) } ?? [],
        ])
    }

    private static let highlights = device([klv("DVID", "F", size: 4, Array("HLMT".utf8)), text("DVNM", "Highlights")])

    private static func read(_ atom: [UInt8]) -> GoProColorProfile? {
        GoProColorProfile.recording(settings: Data(atom + MP4Fixture.zeros(64))).color
    }

    @Test("each log setting is read with the camera that recorded it")
    func logModes() {
        #expect(Self.read(Self.settings(color: "LOG") + Self.highlights) == GoProColorProfile(camera: "MAX2", curve: .gpLog))
        #expect(Self.read(Self.highlights + Self.settings(camera: "MISSION 1", color: "GPLOG2"))
            == GoProColorProfile(camera: "MISSION 1", curve: .gpLog2))
    }

    /// `FLAT` is flat, but not GP-Log: GoPro Labs gives it another log base.
    @Test("every other setting, known or not, is not GP-Log", arguments: [
        "GOPRO", "VIBRANT", "FLAT", "NATURAL", "HDR", "CINEMATIC", "LOG2", "GPLOG", "log", "",
    ])
    func otherModes(color: String) {
        #expect(Self.read(Self.settings(camera: "HERO9 Black", color: color)) == nil)
    }

    @Test("no colour setting, or no camera name, is no profile")
    func missingFields() {
        #expect(Self.read(Self.settings(color: nil)) == nil)
        #expect(Self.read(Self.settings(camera: nil, color: "LOG")) == nil)
        #expect(Self.read(Self.settings(camera: "", color: "LOG")) == nil)
    }

    @Test("only the camera's settings device is asked")
    func otherDevices() {
        #expect(Self.read(Self.settings(color: "LOG", id: MP4Fixture.uint32(2))) == nil)
        #expect(Self.read(Self.settings(color: "LOG", id: Array("HLMT".utf8))) == nil)
        let labs = Self.settings(camera: "HERO13 Black", color: "FLAT") + Self.settings(color: "LOG", id: MP4Fixture.uint32(9))
        #expect(Self.read(labs) == nil)
    }

    @Test("a setting of the wrong type is ignored")
    func wrongType() {
        let atom = Self.device([
            Self.klv("DVID", "L", size: 4, MP4Fixture.uint32(1)), Self.text("MINF", "MAX2"),
            Self.klv("PTCL", "B", Array("LOG".utf8)),
        ])
        #expect(Self.read(atom) == nil)
    }

    @Test("damaged and foreign data is no profile")
    func damaged() {
        #expect(GoProColorProfile.recording(settings: Data()).color == nil)
        #expect(GoProColorProfile.recording(settings: Data(MP4Fixture.zeros(25600))).color == nil)
        #expect(GoProColorProfile.recording(settings: Data("GPMF settings".utf8)).color == nil)
        let whole = Self.settings(color: "LOG")
        for length in stride(from: 1, to: whole.count, by: 3) {
            #expect(GoProColorProfile.recording(settings: Data(whole.prefix(length))).color == nil, "cut at \(length)")
        }
        // A slice, whose indices do not start at zero.
        #expect(GoProColorProfile.recording(settings: Data(MP4Fixture.zeros(5) + whole).dropFirst(5)).color != nil)
    }
}
