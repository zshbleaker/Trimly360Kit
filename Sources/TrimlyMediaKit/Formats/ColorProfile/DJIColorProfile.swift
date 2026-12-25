//
//  DJIColorProfile.swift
//  TrimlyMediaKit
//
//  Whether a DJI recording is log, and which. Nothing standard says so: an
//  Osmo camera tags D-Log M as Rec. 709 and puts the colour mode only in the
//  first sample of its `djmd` track, a protobuf whose field 2 (the stream) has
//  a `ColorMode` message at field 4, its value at field 1. The numbers are
//  `ColorModeType` of DJI's dvtm_library.proto, as published in
//  telemetry-parser: 0 default (left out of the empty message), 1 D-Cinelike,
//  2 D-Log, 9 HLG, 19 D-Log M, 22 D-Log2.
//
//  Measured: on the Osmo Action 5 Pro (`dvtm_ac204`) HLG-tagged recordings read
//  9, Rec. 709 ones read empty, or 19 for D-Log M; D-Log M on the Osmo 360
//  (`dvtm_oq101`) reads 19. D-Log (2) and D-Log2 (22) come from the published
//  enum; no recording with them was seen.
//
//  The place is the product's, not the library's: `dvtm_eagle4_wa530` has the
//  field of view at field 4, and a DJI Flip (`dvtm_flip`) writes no colour mode
//  at all. So only schemas known to have it there are read; `dvtm_ac206`
//  (Osmo Action 6) is on ExifTool's word (`dvtm_ac206_2-4-1`, "ColorMode").
//
//  Pure logic: Foundation only.
//

import Foundation

/// The log profile of a DJI recording. Only cameras known to write their colour
/// mode are read: the Osmo Action 5 Pro, the Osmo Action 6 and the Osmo 360.
public nonisolated struct DJIColorProfile: Equatable, Sendable {
    /// The log curves. The raw values are the camera's.
    public enum Curve: UInt64, Sendable {
        /// D-Log.
        case dLog = 2
        /// D-Log M.
        case dLogM = 19
        /// D-Log2.
        case dLog2 = 22
    }

    /// The camera's name for itself ("DJI OsmoAction5 Pro", "Osmo 360"), or
    /// its schema when it gives none.
    public let camera: String
    /// The curve it recorded with.
    public let curve: Curve

    package init(camera: String, curve: Curve) {
        self.camera = camera
        self.curve = curve
    }

    private static let schemas: Set<String> = ["dvtm_ac204.proto", "dvtm_ac206.proto", "dvtm_oq101.proto"]
    /// The first sample is about 300 bytes.
    private static let maximumSampleBytes = 64 * 1024

    /// The log profile of a recording and the camera that made it, from the first
    /// sample of its `djmd` track alone.
    ///
    /// Reads the heads of the track's tables and that sample synchronously on the
    /// calling thread: call it where blocking is allowed.
    ///
    /// - Returns: Both parts nil for a file without such a track. The body is
    ///   read from any DJI camera, the profile from the known ones only.
    /// - Throws: ``MP4ReadError`` when the tables cannot be read, and
    ///   the errors of `source` as they are.
    public static func recording(_ source: any MediaByteSource) throws -> CameraRecording<Self> {
        guard let sample = try MP4SampleTable.firstSamples(source, entry: "djmd", count: 1).first,
              MP4SampleTable.fits(sample, length: source.length, maximumSize: maximumSampleBytes)
        else { return .init() }
        let payload = try source.read(at: Int64(sample.offset), count: sample.size)
        return .init(body: body(payload), color: decode(payload))
    }

    /// The clip header is common to every `dvtm` schema, so no list of them here.
    private static func body(_ payload: Data) -> CameraBody? {
        guard let clip = ProtobufWireReader.path(payload, [1, 1]) else { return nil }
        let header = ProtobufWireReader.lenientFields(clip)
        guard header.first(where: { $0.number == 1 })?.string?.hasPrefix("dvtm_") == true,
              let serial = header.first(where: { $0.number == 5 })?.string else { return nil }
        return CameraBody(maker: .dji, serial: serial, model: header.first { $0.number == 10 }?.string)
    }

    package static func decode(_ payload: Data) -> Self? {
        guard let clip = ProtobufWireReader.path(payload, [1, 1]) else { return nil }
        let header = ProtobufWireReader.lenientFields(clip)
        guard let schema = header.first(where: { $0.number == 1 })?.string, schemas.contains(schema),
              let mode = ProtobufWireReader.path(payload, [2, 4]),
              let value = ProtobufWireReader.lenientFields(mode)
                .first(where: { $0.number == 1 && $0.wireType == ProtoField.varint })?.integer,
              let curve = Curve(rawValue: value)
        else { return nil }
        let product = header.first { $0.number == 10 }?.string ?? ""
        return Self(camera: product.isEmpty ? schema : product, curve: curve)
    }
}
