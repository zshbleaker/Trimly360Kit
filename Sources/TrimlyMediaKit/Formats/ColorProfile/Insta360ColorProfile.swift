//
//  Insta360ColorProfile.swift
//  TrimlyMediaKit
//
//  Whether an Insta360 recording is I-Log. Its colour tags say Rec. 709 either
//  way; the mode is only in the metadata record of the trailer, in two fields
//  of `ExtraMetadata`, named by telemetry-parser (`src/insta360/extra_info.rs`):
//  - 22 `gamma_mode`, a string: `I_Log`.
//  - 212 `shooting_param_info`, its field 8 `color_mode`: 1 standard, 2 I-Log,
//    3 Dolby, 0 unknown.
//
//  Measured on an X5, masters and LRV proxies: all have field 22, `standard` or
//  `I_Log`, and none has 212; every one is tagged full-range Rec. 709, and the
//  I-Log pictures have a third of the saturation of the others.
//
//  Published only: `I_Log` in field 22 on the X6 (GyroView) and the GO Ultra (go-ultra-editline), and all of 212 (insta360-rs). The ONE R's
//  `log` is an older curve with LUTs of its own, so it is not I-Log here.
//
//  Pure logic: Foundation only.
//

import Foundation

/// The I-Log profile of an Insta360 recording. There is one curve, so the camera
/// is all it says.
public nonisolated struct Insta360ColorProfile: Equatable, Sendable {
    /// The camera's name for itself, "Insta360 X5".
    public let camera: String

    package init(camera: String) {
        self.camera = camera
    }

    /// The I-Log profile of a recording and the camera that made it, from the
    /// metadata at the end of the file.
    ///
    /// Reads synchronously on the calling thread: call it where blocking is
    /// allowed. A file without Insta360 metadata costs one read of 64 KiB.
    ///
    /// - Returns: Both parts nil for a file without that metadata. The profile is
    ///   nil for a recording that is not I-Log, whose fields disagree, or that
    ///   names no camera.
    /// - Throws: The errors of `source` as they are.
    public static func recording(_ source: any MediaByteSource) throws -> CameraRecording<Self> {
        guard let metadata = try Insta360TrailerReader.metadataPayload(source) else { return .init() }
        return .init(body: body(metadata), color: decode(metadata))
    }

    private static func body(_ metadata: Data) -> CameraBody? {
        let fields = ProtobufWireReader.lenientFields(metadata)
        guard let serial = fields.first(where: { $0.number == 1 })?.string else { return nil }
        return CameraBody(maker: .insta360, serial: serial, model: fields.first { $0.number == 2 }?.string)
    }

    package static func decode(_ metadata: Data) -> Self? {
        var camera: String?
        var saysILog: [Bool] = []
        for field in ProtobufWireReader.lenientFields(metadata) {
            switch field.number {
            case 2: camera = camera ?? field.string
            case 22:
                if let mode = field.string { saysILog.append(mode.trimmingCharacters(in: ["\0"]) == "I_Log") }
            case 212:
                guard let parameters = field.bytes, field.isLengthDelimited else { continue }
                saysILog += ProtobufWireReader.lenientFields(parameters)
                    .filter { $0.number == 8 && $0.wireType == ProtoField.varint && $0.integer != 0 }
                    .map { $0.integer == 2 }
            default: break
            }
        }
        guard let camera, !camera.isEmpty, !saysILog.isEmpty, saysILog.allSatisfy({ $0 }) else { return nil }
        return Self(camera: camera)
    }
}
