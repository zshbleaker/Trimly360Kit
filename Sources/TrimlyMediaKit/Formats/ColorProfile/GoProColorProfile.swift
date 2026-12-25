//
//  GoProColorProfile.swift
//  TrimlyMediaKit
//
//  Whether a GoPro recording is log, and which. The `GPMF` atom of the movie's
//  user data has a "Global Settings" device (`DVID` 1) with the camera's name
//  (`MINF`) and its Protune colour (`PTCL`). GoPro lists the values
//  (gpmf-parser docs, "DVID 1, Global Settings"): GOPRO / VIBRANT, FLAT,
//  NATURAL, HDR, LOG, GPLOG2, CINEMATIC.
//
//  Measured: a HERO9 Black reads FLAT and a MAX reads GOPRO. Published only:
//  `LOG` for GP-Log and `GPLOG2` for GP-Log2, from that list;
//  VR180-Silver-Bullet reports `LOG` on GP-Log clips of a MAX 2. FLAT is a log curve of base 113 (GoPro
//  Labs), GP-Log's is 400, so FLAT is not GP-Log.
//
//  Pure logic: Foundation only.
//

import Foundation

/// The log profile of a GoPro recording.
public nonisolated struct GoProColorProfile: Equatable, Sendable {
    /// The log curves. The raw values are what `PTCL` says.
    public enum Curve: String, Sendable {
        /// GP-Log.
        case gpLog = "LOG"
        /// GP-Log2.
        case gpLog2 = "GPLOG2"
    }

    /// The camera's name for itself, "HERO13 Black", "MAX2".
    public let camera: String
    /// The curve it recorded with.
    public let curve: Curve

    package init(camera: String, curve: Curve) {
        self.camera = camera
        self.curve = curve
    }

    /// The log profile of a recording and the camera that made it.
    ///
    /// - Parameter settings: The payload of the `GPMF` box in the movie's user
    ///   data (`moov/udta/GPMF`), without the box header. It is not the `gpmd`
    ///   track. Nothing is read from the file.
    /// - Returns: The body is nil when the settings have no serial number
    ///   (``CameraBody/init(goProCameraID:)`` may help). The profile is nil for a
    ///   recording that is not log, or that names no camera: the curve alone does
    ///   not say how to convert the colours.
    public static func recording(settings: Data) -> CameraRecording<Self> {
        let bytes = [UInt8](settings)
        for device in entries(bytes, 0..<bytes.count) where device.key == "DEVC" && device.type == 0 {
            let settings = entries(bytes, device.payload)
            guard let id = settings.first(where: { $0.key == "DVID" }), id.type == UInt8(ascii: "L"),
                  bytes[id.payload].elementsEqual([0, 0, 0, 1]) else { continue }
            func text(_ key: String) -> String? {
                settings.first { $0.key == key && $0.type == UInt8(ascii: "c") }.map {
                    String(decoding: bytes[$0.payload].prefix { $0 != 0 }, as: UTF8.self)
                }
            }
            let camera = text("MINF") ?? ""
            return .init(
                body: text("CASN").flatMap { CameraBody(maker: .goPro, serial: $0, model: camera) },
                color: camera.isEmpty ? nil : text("PTCL").flatMap(Curve.init).map { Self(camera: camera, curve: $0) }
            )
        }
        return .init()
    }

    private struct Entry {
        let key: String
        let type: UInt8
        let payload: Range<Int>
    }

    /// The KLV entries directly inside `range`, up to the zero padding or the
    /// first one that would run past it.
    private static func entries(_ bytes: [UInt8], _ range: Range<Int>) -> [Entry] {
        var result: [Entry] = []
        var offset = range.lowerBound
        while offset + 8 <= range.upperBound, bytes[offset] != 0 {
            let length = Int(bytes[offset + 5]) * (Int(bytes[offset + 6]) << 8 | Int(bytes[offset + 7]))
            let start = offset + 8
            guard start + length <= range.upperBound else { break }
            result.append(Entry(
                key: MP4Bytes.fourCC(bytes, offset), type: bytes[offset + 4], payload: start..<(start + length)
            ))
            offset = start + (length + 3) / 4 * 4
        }
        return result
    }
}
