//
//  DJIOSVStub.swift
//  Trimly360KitTests
//
//  Synthetic DJI Osmo 360 .osv files for the camd parser tests: the protobuf
//  records of the camd box (a header, a config whose field 6 holds the
//  calibration slots, a frame record), the camd box itself (a small MP4 of
//  its own), and a whole file with the tracks of the real sample. The lens
//  values are those of a real Osmo 360 (firmware 10.00.05.06) as floats, as
//  the camera writes them. Ported from raw360-formats
//  `test/fixtures/dji_osv.stub.dart` (MIT, see THIRD_PARTY_NOTICES.md).
//

import Foundation
import simd

nonisolated enum DJIOSVStub {
    static let model = "Osmo 360"
    static let serial = "95SXN0000000AB"
    static let firmware = "10.00.05.06"

    struct LensValues: Sendable {
        var fx, fy, cx, cy, k1, k2, k3, k4, k5, yaw, pitch, roll: Double
        var quaternion: [Double]
        var tangential: [Double]
    }

    /// Slot 1 of the sample: lens 0, video stream 0, the rear lens.
    static let lens0 = LensValues(
        fx: 1046.37927, fy: 1046.16797, cx: 1920.85339, cy: 1916.73022,
        k1: 0.0681340024, k2: -0.0137970001, k3: 0.0117944004, k4: -0.00733225001, k5: 0.00104408001,
        yaw: 179.5457, pitch: 90.6168823, roll: -1.35562587,
        quaternion: [-0.011197756, 0.00550154177, -0.70320189, 0.710880756],
        tangential: [-0.000548052019, 0.000574573991]
    )

    /// Slot 2 of the sample: lens 1, video stream 1, the front lens.
    static let lens1 = LensValues(
        fx: 1048.02502, fy: 1047.87451, cx: 1910.76611, cy: 1916.24243,
        k1: 0.0644356012, k2: -0.00886799023, k3: 0.00849703979, k4: -0.00639127009, k5: 0.000955505995,
        yaw: -0.522708118, pitch: 90.5974884, roll: 0.403851181,
        quaternion: [0.703410029, 0.710760951, -0.00070360594, 0.00572117651],
        tangential: [-0.000191191997, 0.000472899002]
    )

    /// Slots 11 and 12 of the sample, a calibration of another recording mode.
    static let lens11 = LensValues(
        fx: 1046.13, fy: 1046.13, cx: 1923.86, cy: 1916.5699,
        k1: 0.0681340024, k2: -0.0137970001, k3: 0.0117944004, k4: -0.00733225001, k5: 0.00104408001,
        yaw: 179.40236, pitch: 90.826859, roll: -1.4441991,
        quaternion: [-0.012636213, 0.0051327478, -0.70187402, 0.71217048],
        tangential: [-0.000548052019, 0.000574573991]
    )
    static let lens12 = LensValues(
        fx: 1047.0, fy: 1047.0, cx: 1911.42, cy: 1915.1899,
        k1: 0.0644356012, k2: -0.00886799023, k3: 0.00849703979, k4: -0.00639127009, k5: 0.000955505995,
        yaw: -0.53114146, pitch: 90.407143, roll: 0.29184946,
        quaternion: [0.70458853, 0.7095964, -0.0014585386, 0.0050835768],
        tangential: [-0.000191191997, 0.000472899002]
    )

    private static func packedFloats(_ field: Int, _ values: [Double]) -> [UInt8] {
        Insta360Stub.pbBytesField(field, values.flatMap(Insta360Stub.f32le))
    }

    /// A populated DewarpParams slot: floats 1 to 15, the tangential pair (20)
    /// and the quaternion (21) packed, the lens model (24), then the
    /// quaternion again as a message of four floats (28) unless `withQuaternion`
    /// is false.
    static func dewarpSlot(_ lens: LensValues, width: Double = 3840, height: Double = 3840, withQuaternion: Bool = true) -> [UInt8] {
        typealias S = Insta360Stub
        var bytes: [UInt8] = []
        bytes += S.pbFloatField(1, lens.fx) + S.pbFloatField(2, lens.fy) + S.pbFloatField(3, lens.cx) + S.pbFloatField(4, lens.cy)
        bytes += S.pbFloatField(5, lens.k1) + S.pbFloatField(6, lens.k2) + S.pbFloatField(7, lens.k3) + S.pbFloatField(8, lens.k4)
        bytes += S.pbFloatField(10, width) + S.pbFloatField(11, height)
        bytes += S.pbFloatField(12, lens.yaw) + S.pbFloatField(13, lens.pitch) + S.pbFloatField(14, lens.roll)
        bytes += S.pbFloatField(15, lens.k5)
        bytes += packedFloats(20, lens.tangential)
        bytes += packedFloats(21, lens.quaternion)
        bytes += packedFloats(22, [Double](repeating: 1920, count: 14))
        bytes += packedFloats(23, [Double](repeating: 3735, count: 14))
        bytes += S.pbFloatField(24, 8)
        bytes += packedFloats(27, lens.tangential)
        if withQuaternion {
            bytes += S.pbBytesField(28, (0..<4).flatMap { S.pbFloatField($0 + 1, lens.quaternion[$0]) })
        }
        return bytes
    }

    /// A slot of zeros, as slots 3 to 10 of the sample: packed fields only.
    static func zeroSlot() -> [UInt8] {
        packedFloats(20, [0, 0]) + packedFloats(21, [0, 0, 0, 0])
            + packedFloats(22, [Double](repeating: 0, count: 14)) + packedFloats(23, [Double](repeating: 0, count: 14))
            + packedFloats(27, [0, 0])
    }

    /// A calibration message: `slots` by slot number, in ascending order.
    static func calibration(_ slots: [Int: [UInt8]]) -> [UInt8] {
        slots.keys.sorted().flatMap { Insta360Stub.pbBytesField($0, slots[$0]!) }
    }

    /// The calibration of the sample: slots 1 and 2 hold the two lenses, 3 to
    /// 10 are zero filled, 11 and 12 hold another recording mode.
    static func sampleCalibration(withQuaternion: Bool = true) -> [UInt8] {
        var slots: [Int: [UInt8]] = [
            1: dewarpSlot(lens0, withQuaternion: withQuaternion),
            2: dewarpSlot(lens1, withQuaternion: withQuaternion),
            11: dewarpSlot(lens11),
            12: dewarpSlot(lens12),
        ]
        for slot in 3...10 { slots[slot] = zeroSlot() }
        return calibration(slots)
    }

    /// A config record: a few fields of no consequence, then `calibration` in
    /// `calibrationField` (6 on the Osmo 360).
    static func config(calibration: [UInt8]? = nil, calibrationField: Int = 6) -> [UInt8] {
        typealias S = Insta360Stub
        return S.pbStringField(1, "OQ101  ") + S.pbBytesField(3, [UInt8](repeating: 3, count: 19)) + S.pbBytesField(4, [])
            + S.pbBytesField(5, [8, 1]) + S.pbBytesField(calibrationField, calibration ?? sampleCalibration())
    }

    /// A header record: field 1 names the schema (1), the camera (10), its
    /// serial (5) and firmware (6).
    static func header(model: String = model, serial: String = serial, firmware: String = firmware, schema: String = "dvtm_oq101.proto") -> [UInt8] {
        typealias S = Insta360Stub
        return S.pbBytesField(1, S.pbStringField(1, schema) + S.pbStringField(2, "02.01.13") + S.pbStringField(3, "2.0.5")
            + S.pbStringField(5, serial) + S.pbStringField(6, firmware) + S.pbVarintField(9, 18_471_494_232) + S.pbStringField(10, model))
            + S.pbBytesField(2, [1, 2, 3, 4]) + S.pbBytesField(3, [UInt8](repeating: 5, count: 18))
    }

    /// The records of the mdat of a camd box, as the sample has them: the
    /// header and the config of the first djmd track, a frame record, then the
    /// header and the 36-byte config (no calibration) of the second track, and
    /// a frame record.
    static func camdRecords(header: [UInt8]? = nil, config: [UInt8]? = nil) -> [UInt8] {
        typealias S = Insta360Stub
        return S.pbBytesField(1, header ?? Self.header()) + S.pbBytesField(2, config ?? Self.config())
            + S.pbBytesField(3, [UInt8](repeating: 7, count: 1061))
            + S.pbBytesField(1, S.pbBytesField(1, S.pbStringField(1, "dvtm_oq101.proto")))
            + S.pbBytesField(2, MP4Fixture.zeros(36)) + S.pbBytesField(3, [UInt8](repeating: 7, count: 124))
    }

    /// A camd box: a small MP4 of its own (ftyp, free, an mdat of `records`, an empty moov).
    static func camdBox(_ records: [UInt8]) -> [UInt8] {
        MP4Fixture.box("camd", MP4Fixture.box("ftyp", Array("isom".utf8) + MP4Fixture.zeros(4) + Array("isomiso2".utf8))
            + MP4Fixture.box("free") + MP4Fixture.box("mdat", records) + MP4Fixture.box("moov"))
    }

    private static func video(_ trackID: Int) -> [UInt8] {
        MP4Fixture.videoTrack(
            [], width: 3840, height: 3840,
            config: MP4Fixture.hvcC(profile: 2, highTier: true, flags: 0x2000_0000, level: 156, bitDepth: 10),
            timescale: 25000, timeToSample: [(585, 1000)], trackID: trackID,
            handlerType: "vide", handlerName: "VideoHandler", durationTicks: 585_000
        )
    }

    /// The moov box of the sample: two square HEVC Main 10 videos, the sound,
    /// two djmd and two dbgi metadata tracks.
    static func osvMoov() -> [UInt8] {
        MP4Fixture.moov([
            video(1),
            video(2),
            MP4Fixture.audioTrack(trackID: 3, handlerType: "soun", handlerName: "SoundHandler"),
            MP4Fixture.entryTrack("djmd", handlerType: "meta", handlerName: "CAM meta", trackID: 4),
            MP4Fixture.entryTrack("djmd", handlerType: "meta", handlerName: "CAM meta", trackID: 5),
            MP4Fixture.entryTrack("dbgi", handlerType: "meta", handlerName: "CAM dbgi", trackID: 6),
            MP4Fixture.entryTrack("dbgi", handlerType: "meta", handlerName: "CAM dbgi", trackID: 7),
        ])
    }

    /// An Osmo 360 file: ftyp, the media data, the moov box, then `camd` (the
    /// camd box of the sample's records by default).
    static func osvFile(camd: [UInt8]? = nil) -> Data {
        MP4Fixture.file(osvMoov(), moovAtEnd: true, trailing: camd ?? camdBox(camdRecords()))
    }

    /// The djmd samples of a recording: the header, then a frame for each attitude
    /// (nil: a frame without one).
    private static func djmd(_ attitudes: [simd_quatd?]) -> [[UInt8]] {
        let pb = Insta360Stub.self
        var payloads: [[UInt8]] = [pb.pbBytesField(1, pb.pbStringField(1, "dvtm_oq101.proto"))]
        for attitude in attitudes {
            var camera = pb.pbBytesField(10, pb.pbFloatField(4, -1))
            if let q = attitude {
                let message = pb.pbFloatField(1, q.real) + pb.pbFloatField(2, q.imag.x)
                    + pb.pbFloatField(3, q.imag.y) + pb.pbFloatField(4, q.imag.z)
                camera = pb.pbBytesField(9, message) + camera
            }
            payloads.append(pb.pbBytesField(3, pb.pbBytesField(1, pb.pbVarintField(1, 2)) + pb.pbBytesField(2, camera)))
        }
        return payloads
    }

    /// An Osmo 360 file with the camd box of the sample and the djmd track of `attitudes`.
    static func recording(_ attitudes: [simd_quatd?]) -> Data {
        MP4Fixture.metadataFile(
            entry: "djmd", payloads: djmd(attitudes), ticks: 20, timescale: 1000,
            trailing: camdBox(camdRecords())
        )
    }
}
