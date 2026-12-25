//
//  SphericalBaselineInputs.swift
//  Trimly360KitTests
//
//  Synthetic containers for the seven frozen kernel inputs. The telemetry
//  fixtures add motion samples to the package's camera stubs.
//  Changing an input changes the frozen files.
//

#if os(macOS)
import TrimlyMediaKitTestSupport
@_spi(Trimly360Kit) import TrimlyMediaKit
import Foundation
import simd
@testable import Trimly360Kit

nonisolated struct SphericalBaselineInput: Sendable {
    var name: String
    var request: SphericalProbeRequest
    var bytes: Data

    var source: MediaDataSource { MediaDataSource(bytes) }

    func layout() throws -> SphericalLayout? {
        try request.inspect(reading: source).layout
    }

    static func named(_ name: String) throws -> SphericalBaselineInput {
        guard let input = all.first(where: { $0.name == name }) else { throw CocoaError(.fileNoSuchFile) }
        return input
    }

    // MARK: - Requests

    private static func square(_ ids: [Int32]) -> [SphericalVideoTrack] {
        ids.map { .init(id: $0, width: 3840, height: 3840) }
    }

    static let insta360TwoTracks = SphericalProbeRequest(pathExtension: "insv", videoTracks: square([1, 2]))
    static let insta360SideBySide = SphericalProbeRequest(
        pathExtension: "insv", videoTracks: [.init(id: 1, width: 5760, height: 2880)]
    )
    static let dji = SphericalProbeRequest(pathExtension: "osv", videoTracks: square([1, 2]))
    static let goPro = SphericalProbeRequest(pathExtension: "360", videoTracks: [
        .init(id: 1, width: 4096, height: 1344), .init(id: 6, width: 4096, height: 1344),
    ])
    static let stitched = SphericalProbeRequest(
        pathExtension: "mp4", videoTracks: [.init(id: 1, width: 3840, height: 1920)]
    )

    private static let all: [SphericalBaselineInput] = [
        .init(name: "insta360-v6-two-tracks", request: insta360TwoTracks, bytes: Insta360Stub.x5Video()),
        .init(name: "insta360-v1-two-tracks", request: insta360TwoTracks,
              bytes: Insta360Stub.x5Video(metadata: Insta360Stub.x3Metadata(offsetV3: nil))),
        .init(name: "insta360-v3-side-by-side", request: insta360SideBySide, bytes: Insta360Stub.x3Video()),
        .init(name: "insta360-imu-two-tracks", request: insta360TwoTracks, bytes: insta360Motion),
        .init(name: "dji-camd-djmd", request: dji, bytes: djiFile(camd: true, frames: 20)),
        .init(name: "gopro-grav", request: goPro, bytes: goProGravity),
        .init(name: "stitched-cropped", request: stitched,
              bytes: stitchedFile(top: 0.1, bottom: 0.2, left: 0.05, right: 0.15)),
    ]

    private static func stitchedFile(top: Double = 0, bottom: Double = 0, left: Double = 0, right: Double = 0) -> Data {
        let box = MP4Fixture.sv3dEquirectangular(top: top, bottom: bottom, left: left, right: right)
        return MP4Fixture.file(MP4Fixture.moov([
            MP4Fixture.videoTrack([box], width: 3840, height: 1920, trackID: 1, handlerType: "vide"),
        ]))
    }

    // MARK: - Telemetry

    /// Six one-second gpmd packets with CORI and GRAV.
    static let goProGravity = GoProStub.fileWithGravity(packetCount: 6, cameraOrientation: true)
    /// An Osmo 360 whose djmd track has a header sample and `frames` frames at
    /// 50 fps, pitching and turning; with the camd box of the sample or without.
    static func djiFile(camd: Bool, frames: Int) -> Data {
        let pb = Insta360Stub.self
        var payloads: [[UInt8]] = [pb.pbBytesField(1, pb.pbStringField(1, "dvtm_oq101.proto"))]
        for index in 0..<frames {
            let q = simd_quatd(angle: (30 + Double(index % 40)) * .pi / 180, axis: SIMD3(0, 1, 0))
                * simd_quatd(angle: Double(index % 90) * .pi / 180, axis: SIMD3(0, 0, 1))
            let message = pb.pbFloatField(1, q.real) + pb.pbFloatField(2, q.imag.x)
                + pb.pbFloatField(3, q.imag.y) + pb.pbFloatField(4, q.imag.z)
            let camera = pb.pbBytesField(9, message) + pb.pbBytesField(10, pb.pbFloatField(4, -1))
            payloads.append(pb.pbBytesField(3, pb.pbBytesField(1, pb.pbVarintField(1, 2)) + pb.pbBytesField(2, camera)))
        }
        return metadataFile(
            entry: "djmd", payloads: payloads, ticks: 20, timescale: 1000,
            trailing: camd ? DJIOSVStub.camdBox(DJIOSVStub.camdRecords()) : []
        )
    }

    /// An MP4 whose one metadata track has sample entry `entry` and the samples
    /// `payloads`, one per chunk, after a video track.
    private static func metadataFile(
        entry: String, payloads: [[UInt8]], ticks: Int, timescale: Int, trailing: [UInt8]
    ) -> Data {
        var position = MP4Fixture.ftyp.count + 8
        let offsets = payloads.map { payload in
            defer { position += payload.count }
            return position
        }
        let one = MP4Fixture.uint32(1)
        let count = MP4Fixture.uint32(payloads.count)
        let tables = MP4Fixture.fullBox("stsd", one + MP4Fixture.box(entry, MP4Fixture.zeros(8)))
            + MP4Fixture.fullBox("stts", one + count + MP4Fixture.uint32(ticks))
            + MP4Fixture.fullBox("stsc", one + one + one + one)
            + MP4Fixture.fullBox("stsz", MP4Fixture.uint32(0) + count + payloads.flatMap { MP4Fixture.uint32($0.count) })
            + MP4Fixture.fullBox("stco", count + offsets.flatMap { MP4Fixture.uint32($0) })
        let track = MP4Fixture.box("trak", MP4Fixture.box("mdia",
            MP4Fixture.mdhd(timescale: timescale, duration: ticks * payloads.count)
                + MP4Fixture.box("minf", MP4Fixture.box("stbl", tables))))
        let moov = MP4Fixture.moov([MP4Fixture.videoTrack([], width: 64, height: 64, trackID: 1, handlerType: "vide"), track])
        return MP4Fixture.file(moov, moovAtEnd: true, mdat: MP4Fixture.box("mdat", payloads.flatMap { $0 }), trailing: trailing)
    }

    /// An Insta360 trailer with one second of raw 1 kHz IMU, the camera
    /// turning and swaying, and the times of 60 frames.
    static let insta360Motion: Data = {
        var metadata = Insta360Stub.x5Metadata(crop: true)
        metadata += Insta360Stub.pbVarintField(24, 1_099_999)
        metadata += Insta360Stub.pbVarintField(62, 1)
        metadata += Insta360Stub.pbBytesField(65, Insta360Stub.pbVarintField(1, 32) + Insta360Stub.pbVarintField(2, 2000))
        var imu: [UInt8] = []
        for index in 0..<1000 {
            let sway = (index % 200) - 100
            imu += Insta360Stub.u64le(1_002_800 + 1000 * index)
            imu += Insta360Stub.u16le(32768 - 1024) + Insta360Stub.u16le(32768 + sway) + Insta360Stub.u16le(32768 - sway / 2)
            imu += Insta360Stub.u16le(32768 + 1475 + sway) + Insta360Stub.u16le(32768 + 4 * sway) + Insta360Stub.u16le(32768 - 2 * sway)
        }
        var frames: [UInt8] = []
        for index in 0..<60 {
            frames += Insta360Stub.u64le(1_000_000 + 33_333 * index) + Insta360Stub.f64le(0.004)
        }
        let tail = Insta360Stub.indexedTail(metadata: metadata, imu: imu, padTo: 4096, extraRecords: [(id: 4, payload: frames)])
        return Data(MP4Fixture.zeros(64) + tail)
    }()
}
#endif
