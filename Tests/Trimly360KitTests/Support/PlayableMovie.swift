//
//  PlayableMovie.swift
//  Trimly360KitTests
//
//  A movie file AVFoundation opens, made of boxes: what it takes beyond the
//  files of `MP4Fixture` is a sample table with a sample in it and a complete
//  sample entry. Track ids, sizes and the boxes in the sample entry are free,
//  which no movie writer allows. The one sample is not a picture; nothing here
//  decodes.
//

import TrimlyMediaKitTestSupport
import Foundation

nonisolated enum PlayableMovie {
    /// A video track. `boxes` go into its sample entry.
    static func video(_ id: Int, _ width: Int, _ height: Int, boxes: [UInt8] = [], isEnabled: Bool = true) -> [UInt8] {
        typealias M = MP4Fixture
        let header = M.box("tkhd", [0, 0, 0, isEnabled ? 3 : 2] + M.zeros(8) + M.uint32(id) + M.zeros(4) + M.uint32(1000) + M.zeros(60))
        // Data reference 1 and "no color table" are what AVFoundation insists on.
        let entry = M.zeros(6) + M.uint16(1) + M.zeros(16) + M.uint16(width) + M.uint16(height)
            + M.zeros(48) + [0xFF, 0xFF] + boxes
        let tables = M.fullBox("stsd", M.uint32(1) + M.box("jpeg", entry))
            + M.stts([(count: 1, duration: 1000)])
            + M.fullBox("stsc", M.uint32(1) + M.uint32(1) + M.uint32(1) + M.uint32(1))
            + M.fullBox("stsz", M.uint32(16) + M.uint32(1))
            + M.fullBox("stco", M.uint32(1) + M.uint32(M.ftyp.count + 8))
        return M.box("trak", header + M.box("mdia", M.mdhd(timescale: 1000, duration: 1000) + M.hdlr("vide")
            + M.box("minf", M.fullBox("vmhd", M.zeros(8)) + M.box("stbl", tables))))
    }

    static func file(_ tracks: [[UInt8]], trailing: [UInt8] = []) -> Data {
        MP4Fixture.file(MP4Fixture.moov(tracks, mvhd: MP4Fixture.mvhd(timescale: 1000, duration: 1000)), moovAtEnd: true, trailing: trailing)
    }

    /// The box in which a format description finds a projection (`equi`, `hequ`)
    /// and how a stereo picture is packed (`side`, `over`).
    static func declaration(_ projection: String, packing: String? = nil) -> [UInt8] {
        typealias M = MP4Fixture
        return M.box("vexu", M.box("proj", M.fullBox("prji", Array(projection.utf8)))
            + (packing.map { M.box("pack", M.fullBox("pkin", Array($0.utf8))) } ?? []))
    }

    // MARK: - Recordings

    /// An Insta360 X5 recording with a still camera in its IMU record.
    static func insta360(withTrailer: Bool = true) -> Data {
        typealias S = Insta360Stub
        let metadata = S.x5Metadata(crop: true) + S.pbVarintField(62, 1)
            + S.pbBytesField(65, S.pbVarintField(1, 32) + S.pbVarintField(2, 2000))
        let imu = S.rawImuSamples([(Int, Int, Int)](repeating: (32768 - 1024, 32768, 32768), count: 200))
        return file(
            [video(1, 3840, 3840), video(2, 3840, 3840)],
            trailing: withTrailer ? S.indexedTail(metadata: metadata, imu: imu, padTo: 4096) : []
        )
    }

    /// A DJI Osmo 360 recording, its second lens disabled as the camera does it.
    static func dji() -> Data {
        file([video(1, 3840, 3840), video(2, 3840, 3840, isEnabled: false)], trailing: DJIOSVStub.camdBox(DJIOSVStub.camdRecords()))
    }

    /// The two face tracks of a GoPro MAX recording, without telemetry.
    static func goPro() -> Data {
        file([video(1, 4096, 1344), video(6, 4096, 1344)])
    }

    /// A finished video with `boxes` in its sample entry.
    static func stitched(_ boxes: [UInt8]...) -> Data {
        file([video(1, 3840, 1920, boxes: boxes.flatMap { $0 })])
    }
}
