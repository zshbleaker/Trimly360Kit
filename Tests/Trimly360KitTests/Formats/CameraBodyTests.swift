//
//  CameraBodyTests.swift
//  Trimly360KitTests
//
//  Which camera made a recording, as in which one of two of the same model.
//  The places the numbers are read from are listed in `CameraBody`'s header; the
//  numbers here are made up.
//

import TrimlyMediaKitTestSupport
@_spi(Trimly360Kit) import TrimlyMediaKit
import Foundation
import Testing
@testable import Trimly360Kit

@Suite("Camera body")
struct CameraBodyTests {
    private static let pb = Insta360Stub.self

    // MARK: The value

    @Test("the maker and the serial number are the camera; the model only names it")
    func identity() throws {
        let one = try #require(CameraBody(maker: .dji, serial: "TESTDJI00ABCDE", model: "DJI OsmoAction5 Pro"))
        #expect(one == CameraBody(maker: .dji, serial: "TESTDJI00ABCDE", model: nil))
        #expect(one.hashValue == CameraBody(maker: .dji, serial: "TESTDJI00ABCDE", model: nil)?.hashValue)
        #expect(one != CameraBody(maker: .dji, serial: "TESTDJI00ABCDF", model: "DJI OsmoAction5 Pro"))
        #expect(one != CameraBody(maker: .insta360, serial: "TESTDJI00ABCDE", model: "DJI OsmoAction5 Pro"))
    }

    @Test("the padding around a serial number is not part of it")
    func padding() {
        #expect(CameraBody(maker: .goPro, serial: "TESTGOPRO00001\0\0", model: "HERO9 Black\0\0")
            == CameraBody(maker: .goPro, serial: " TESTGOPRO00001", model: nil))
        #expect(CameraBody(maker: .goPro, serial: "TESTGOPRO00001", model: "HERO9 Black\0")?.model == "HERO9 Black")
        #expect(CameraBody(maker: .goPro, serial: "TESTGOPRO00001", model: "\0")?.model == nil)
    }

    /// Two cameras that both say "0000000000" are not one camera.
    @Test("a placeholder or damaged serial number is no camera", arguments: [
        "", "\0\0\0\0", "1234567", "00000000000000", "FFFFFFFFFFFFFFFF", "0000000001", "TESTDJI0\u{FFFD}ABCDE", "TEST DJI00ABCDE",
        String(repeating: "TESTDJI00ABCDE", count: 8),
    ])
    func placeholders(serial: String) {
        #expect(CameraBody(maker: .dji, serial: serial, model: "DJI OsmoAction5 Pro") == nil)
    }

    // MARK: DJI

    private static func dji(
        schema: String = "dvtm_ac204.proto", serial: String? = "TESTDJI00ABCDE", mode: Int? = nil, entry: String = "djmd"
    ) throws -> CameraRecording<DJIColorProfile> {
        let clip = pb.pbStringField(1, schema) + (serial.map { pb.pbStringField(5, $0) } ?? [])
            + pb.pbStringField(6, "01.02.03.04") + pb.pbVarintField(9, 9_876_543_210) + pb.pbStringField(10, "DJI Camera")
        let payload = pb.pbBytesField(1, pb.pbBytesField(1, clip))
            + pb.pbBytesField(2, mode.map { pb.pbBytesField(4, pb.pbVarintField(1, $0)) } ?? [])
        return try DJIColorProfile.recording(MediaDataSource(MP4Fixture.metadataFile(
            entry: entry, payloads: [payload, [8, 1]], ticks: 1001, timescale: 60000
        )))
    }

    /// Unlike the colour mode, the clip header is the same in all of DJI's products.
    @Test("a DJI recording names its camera whatever its schema and colour", arguments: [
        "dvtm_ac204.proto", "dvtm_flip.proto", "dvtm_oq101.proto", "dvtm_wm265e.proto",
    ])
    func djiBody(schema: String) throws {
        let recording = try Self.dji(schema: schema)
        #expect(recording.body == CameraBody(maker: .dji, serial: "TESTDJI00ABCDE", model: nil))
        #expect(recording.body?.model == "DJI Camera")
        #expect(recording.color == nil)
    }

    @Test("one read answers for the camera and the log")
    func djiBoth() throws {
        let recording = try Self.dji(mode: 19)
        #expect(recording.body != nil)
        #expect(recording.color == DJIColorProfile(camera: "DJI Camera", curve: .dLogM))
    }

    @Test("another protobuf, no serial number or no djmd track is no camera")
    func djiUnknown() throws {
        #expect(try Self.dji(schema: "something.proto").body == nil)
        #expect(try Self.dji(serial: nil).body == nil)
        #expect(try Self.dji(serial: "").body == nil)
        #expect(try Self.dji(entry: "gpmd").body == nil)
    }

    // MARK: Insta360

    private static func insta360(_ metadata: [UInt8]) throws -> CameraRecording<Insta360ColorProfile> {
        try Insta360ColorProfile.recording(
            MediaDataSource(Data(MP4Fixture.zeros(64) + pb.indexedTail(metadata: metadata)))
        )
    }

    @Test("an Insta360 recording names its camera, log or not")
    func insta360Body() throws {
        let metadata = Self.pb.pbStringField(1, "TESTINSTA0ABCD") + Self.pb.pbStringField(2, Self.pb.x5Model)
        let standard = try Self.insta360(metadata + Self.pb.pbStringField(22, "standard"))
        #expect(standard.body == CameraBody(maker: .insta360, serial: "TESTINSTA0ABCD", model: nil))
        #expect(standard.body?.model == "Insta360 X5")
        #expect(standard.color == nil)
        #expect(try Self.insta360(metadata + Self.pb.pbStringField(22, "I_Log")).color?.camera == "Insta360 X5")
        #expect(try Self.insta360(Self.pb.pbStringField(2, Self.pb.x5Model)).body == nil)
        #expect(try Insta360ColorProfile.recording(MediaDataSource(Data(MP4Fixture.zeros(256)))).body == nil)
    }

    // MARK: GoPro

    private static func goPro(serial: String?, id: [UInt8] = MP4Fixture.uint32(1)) -> CameraRecording<GoProColorProfile> {
        GoProColorProfile.recording(settings: Data(GoProColorProfileTests.settings(
            camera: "HERO9 Black", color: "FLAT", serial: serial, id: id
        ) + MP4Fixture.zeros(64)))
    }

    @Test("a GoPro's settings name its camera, log or not")
    func goProBody() {
        let recording = Self.goPro(serial: "TESTGOPRO00001")
        #expect(recording.body == CameraBody(maker: .goPro, serial: "TESTGOPRO00001", model: nil))
        #expect(recording.body?.model == "HERO9 Black")
        #expect(recording.color == nil)
        #expect(Self.goPro(serial: nil).body == nil)
        #expect(Self.goPro(serial: "TESTGOPRO00001", id: Array("HLMT".utf8)).body == nil)
    }

    @Test("a GoPro without the text serial is known by its CAME atom, and never as the same camera as one with it")
    func goProCameraID() throws {
        let atom = Data((1...16).map { UInt8($0 * 13) })
        let body = try #require(CameraBody(goProCameraID: atom))
        #expect(body == CameraBody(goProCameraID: atom))
        #expect(body != CameraBody(goProCameraID: Data(atom.reversed())))
        #expect(body != Self.goPro(serial: "TESTGOPRO00001").body)
        #expect(CameraBody(goProCameraID: Data(repeating: 0, count: 16)) == nil)
        #expect(CameraBody(goProCameraID: Data([1, 2])) == nil)
    }
}
