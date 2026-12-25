//
//  DJICamdBox.swift
//  Trimly360Kit
//
//  The calibration of the DJI Osmo 360 in its raw .osv videos. The file is
//  an MP4 (two square HEVC video tracks, one per lens, the sound, the djmd
//  and dbgi metadata tracks) followed by a top-level `camd` box, itself a
//  complete MP4 whose mdat is a flat run of length-delimited protobuf
//  fields: 1 a header, 2 a config, 3 a record per frame. The config holds
//  the calibration of the lenses in its field 6, one message per slot
//  (2-6-n): slots 1 and 2 are the lenses of video streams 0 (rear) and 1
//  (front), 3 to 10 are zero filled, 11 to 24 hold other recording modes.
//  Each slot is a DewarpParams of the Kannala-Brandt fisheye model with five
//  radial terms, the pose of the lens in yaw, pitch and roll, and its
//  rotation as a quaternion.
//
//  Ported from raw360-formats `lib/src/dji_osv.dart` (MIT), which follows
//  OSVplat (MIT, Copyright (c) 2026 Piotr Godlewski) for the camd records;
//  the field names come from telemetry-parser's dvtm_library.proto. The same
//  layout was read on another Osmo 360 (a box of 262 224 bytes).
//  See THIRD_PARTY_NOTICES.md.
//

@_spi(Trimly360Kit) import TrimlyMediaKit
import Foundation

/// What the camd box of an Osmo 360 file says.
nonisolated struct DJIOSVCalibration: Hashable, Sendable {
    /// Name of the camera (header 1-1-10), "Osmo 360".
    var model: String?
    /// Serial number of the camera (1-1-5).
    var serial: String?
    /// Firmware version (1-1-6).
    var firmware: String?
    /// Name of the protobuf schema of the records (1-1-1), "dvtm_oq101.proto".
    var schema: String?
    /// The Kannala-Brandt calibration of the two lenses, lens 0 the rear one
    /// (video stream 0), lens 1 the front one (stream 1); its source is the file.
    var calibration: LensCalibration
}

nonisolated enum DJICamdBox {
    /// The schema the header of the Osmo 360 names; another one is read the same way.
    static let schema = "dvtm_oq101.proto"

    /// Most bytes of the mdat of the camd box read: the first header and
    /// config come first (166 and 5 520 bytes on the sample), the per-frame
    /// records after them.
    static let maxCamdPayloadLength = 256 * 1024

    /// Bound on the child boxes of camd walked.
    private static let maxCamdChildren = 16
    /// Bytes read at once from the start of the content of camd: its small
    /// boxes before mdat (ftyp and free, 36 bytes on the sample) and the
    /// header of mdat.
    private static let camdHeadLength = 4 * 1024
    /// A quaternion is taken as a rotation when its norm is within this of 1.
    private static let quaternionNormTolerance = 1e-3

    /// Reads the calibration of the DJI .osv file `source` reads: a few
    /// header reads to reach the camd box after moov, then at most 256 KiB
    /// of its mdat; nil when the file has no camd box or no usable
    /// calibration in it. Errors of `source` are not caught.
    static func read(_ source: MediaByteSource) throws -> DJIOSVCalibration? {
        let boxes = try MP4Container.topLevelBoxes(source)
        guard let camd = boxes.last(where: { $0.type == "camd" }) else { return nil }
        let contentStart = camd.offset + Int64(camd.headerLength)
        let end = camd.size.map { camd.offset + $0 }
        guard let payload = try mdatPayload(source, start: contentStart, end: end), !payload.isEmpty else { return nil }
        return parseRecords(payload)
    }

    /// The calibration in `records`, the start of the mdat of a camd box (a
    /// run of protobuf fields: 1 header, 2 config, 3 frame record); nil
    /// without a config that holds a usable calibration.
    static func parseRecords(_ records: Data) -> DJIOSVCalibration? {
        var header: Data?
        var lenses: [Slot]?
        for field in ProtobufWireReader.lenientFields(records) where field.isLengthDelimited {
            if field.number == 1 {
                header = header ?? field.bytes
            } else if field.number == 2, lenses == nil {
                lenses = calibrationLenses(field.bytes!)
            }
            if header != nil, lenses != nil { break }
        }

        let info = header.flatMap { ProtobufWireReader.path($0, [1]) }
        func text(_ number: Int) -> String? {
            guard let info else { return nil }
            for field in ProtobufWireReader.lenientFields(info) where field.number == number && field.isLengthDelimited {
                let value = field.string?.trimmingCharacters(in: .whitespacesAndNewlines)
                return value?.isEmpty == false ? value : nil
            }
            return nil
        }
        guard let lenses, let calibration = calibration(lenses, serial: text(5), cameraModel: text(10)) else { return nil }
        return DJIOSVCalibration(model: text(10), serial: text(5), firmware: text(6), schema: text(1), calibration: calibration)
    }

    /// Mean values of the four lenses of two real Osmo 360 units, for a file
    /// without a readable camd box: the seams may be off by a few pixels.
    /// Lens 0 faces backwards, lens 1 forwards, the camera taken as upright.
    static func nominalOsmo360() -> LensCalibration {
        let side = 3840.0
        func lens(_ index: Int) -> Lens {
            Lens(cx: 1912.9 + Double(index) * side, cy: 1918.4, yaw: index == 0 ? 180 : 0, pitch: 90, roll: 0,
                 fx: 1047.3, fy: 1047.3, k1: 0.06586, k2: -0.01104, k3: 0.009376, k4: -0.006463, k5: 0.0009427,
                 // M(180, 90, 0) and M(0, 90, 0) times the view to world rotation
                 viewToLens: index == 0 ? Mat3([-1, 0, 0, 0, 1, 0, 0, 0, -1]) : .identity)
        }
        return LensCalibration(
            model: .kannalaBrandt, lenses: [lens(0), lens(1)], canvasSquare: side, cameraModel: "Osmo 360", source: .nominal,
            maxTheta: LensProjection.djiMaxTheta, blendStart: LensProjection.djiBlendStart, blendEnd: LensProjection.djiBlendEnd
        )
    }

    // MARK: - The camd box

    /// The payload of the mdat box among the children of the camd box whose
    /// content runs from `start` to `end` (to the end of the file when nil),
    /// at most `maxCamdPayloadLength` bytes of it.
    private static func mdatPayload(_ source: MediaByteSource, start: Int64, end: Int64?) throws -> Data? {
        let headLength = end.map { min(Int64(camdHeadLength), $0 - start) } ?? Int64(camdHeadLength)
        guard headLength > 0 else { return nil }
        let head = [UInt8](try source.read(at: start, count: Int(headLength)))
        var offset: Int64 = 0
        for _ in 0..<maxCamdChildren {
            // The headers past the first bytes read cost a read each
            let bytes: [UInt8]
            if Int(offset) + 16 <= head.count {
                bytes = Array(head[Int(offset)..<(Int(offset) + 16)])
            } else {
                bytes = [UInt8](try source.read(at: start + offset, count: 16))
            }
            guard bytes.count >= 8, end == nil || start + offset + 8 <= end! else { return nil }
            var size = Int64(MP4Bytes.u32(bytes, 0))
            let type = MP4Bytes.fourCC(bytes, 4)
            var headerLength: Int64 = 8
            if size == 1 {
                guard bytes.count >= 16 else { return nil }
                size = Int64(bitPattern: MP4Bytes.u64(bytes, 8))
                headerLength = 16
            }
            let available = end.map { $0 - start - offset }
            if size == 0 {
                // Runs to the end of camd
                size = available ?? Int64(maxCamdPayloadLength) + headerLength
            }
            guard size >= headerLength, available == nil || size <= available! else { return nil }
            if type == "mdat" {
                let payloadStart = offset + headerLength
                let length = Int(min(size - headerLength, Int64(maxCamdPayloadLength)))
                if Int(payloadStart) + length <= head.count {
                    return Data(head[Int(payloadStart)..<(Int(payloadStart) + length)])
                }
                return try source.read(at: start + payloadStart, count: length)
            }
            offset += size
        }
        return nil
    }

    // MARK: - Slots

    /// One populated slot of the calibration: a DewarpParams. `values` holds
    /// sub-fields 1 to 19 by number: fx, fy, cx, cy, k1 to k4, xi, width,
    /// height, yaw, pitch, roll, k5, k6 to k9. `quaternion` is sub-field 28,
    /// cam_extri_q: w, x, y, z.
    private struct Slot {
        var values: [Int: Double]
        var quaternion: [Double]?
        subscript(_ number: Int) -> Double? { values[number] }
    }

    /// The first two populated slots of the calibration of `config`: those of
    /// field 6, else of the first other length-delimited field that has two
    /// (the Avata 360 keeps its calibration in field 5). Nil without.
    private static func calibrationLenses(_ config: Data) -> [Slot]? {
        let fields = ProtobufWireReader.lenientFields(config)
        if let six = fields.first(where: { $0.number == 6 && $0.isLengthDelimited }), let lenses = populatedSlots(six.bytes!) {
            return lenses
        }
        for field in fields where field.number != 6 && field.isLengthDelimited {
            if let lenses = populatedSlots(field.bytes!) { return lenses }
        }
        return nil
    }

    /// The first two slots of the calibration message whose sub-fields 1 to
    /// 8 are all floats and whose fx is positive, in their order; nil when
    /// there are fewer.
    private static func populatedSlots(_ calibration: Data) -> [Slot]? {
        var lenses: [Slot] = []
        for slot in ProtobufWireReader.lenientFields(calibration) where slot.isLengthDelimited {
            if let lens = self.slot(slot.bytes!) {
                lenses.append(lens)
                if lenses.count == 2 { return lenses }
            }
        }
        return nil
    }

    /// The DewarpParams of a slot, nil when it is not populated. The
    /// tangential terms (sub-field 20, about a pixel at the rim) and k6 to k9
    /// (zeros on the files seen) are left out.
    private static func slot(_ bytes: Data) -> Slot? {
        var values: [Int: Double] = [:]
        var floats = Set<Int>()
        var quaternion: [Double]?
        for field in ProtobufWireReader.lenientFields(bytes) {
            let number = field.number
            if number == 28, field.isLengthDelimited {
                quaternion = quaternion ?? self.quaternion(field.bytes!)
            } else if (1...19).contains(number), values[number] == nil, let value = field.asDouble, value.isFinite {
                values[number] = value
                if field.wireType == ProtoField.fixed32 { floats.insert(number) }
            }
        }
        guard (1...8).allSatisfy(floats.contains), let fx = values[1], fx > 0 else { return nil }
        return Slot(values: values, quaternion: quaternion)
    }

    /// cam_extri_q: w (1), x (2), y (3), z (4), floats; nil unless all four are there.
    private static func quaternion(_ bytes: Data) -> [Double]? {
        var values: [Int: Double] = [:]
        for field in ProtobufWireReader.lenientFields(bytes) {
            if (1...4).contains(field.number), let value = field.float32, value.isFinite, values[field.number] == nil {
                values[field.number] = value
            }
        }
        guard values.count == 4 else { return nil }
        return [values[1]!, values[2]!, values[3]!, values[4]!]
    }

    /// The rotation of a quaternion (w, x, y, z) when its norm is within the tolerance of 1.
    private static func rotation(_ q: [Double]?) -> Mat3? {
        guard let q else { return nil }
        let norm = (q[0] * q[0] + q[1] * q[1] + q[2] * q[2] + q[3] * q[3]).squareRoot()
        guard abs(norm - 1) <= quaternionNormTolerance else { return nil }
        return Mat3.quaternion(w: q[0], x: q[1], y: q[2], z: q[3])
    }

    /// The calibration of the two slots: the canvas is one square of the slot
    /// width per lens, lens 1 to the right of lens 0. Lens 0 is placed by its
    /// yaw, pitch and roll; lens 1 relative to it by their two quaternions
    /// (Q1 · Q0ᵀ), which agree with the yaw, pitch and roll reading within
    /// 0.3 to 1.5 degrees on two units and give continuous seams on the real
    /// sample where that reading does not, else by its own yaw, pitch and
    /// roll. Nil without a square slot or a pose.
    private static func calibration(_ lenses: [Slot], serial: String?, cameraModel: String?) -> LensCalibration? {
        guard lenses.count == 2 else { return nil }
        let lens0 = lenses[0], lens1 = lenses[1]
        guard let width = lens0[10], let height = lens0[11], width > 0, width == height else { return nil }
        if let w1 = lens1[10], w1 != width { return nil }
        if let h1 = lens1[11], h1 != height { return nil }
        func pose(_ lens: Slot) -> Mat3? {
            guard let yaw = lens[12], let pitch = lens[13], let roll = lens[14] else { return nil }
            return LensProjection.djiLensRotation(yaw: yaw, pitch: pitch, roll: roll) * LensProjection.djiViewToWorld
        }
        guard let viewToLens0 = pose(lens0) else { return nil }
        let q0 = rotation(lens0.quaternion)
        let q1 = rotation(lens1.quaternion)
        let viewToLens1: Mat3?
        if let q0, let q1 {
            viewToLens1 = q1 * q0.transposed * viewToLens0
        } else {
            viewToLens1 = pose(lens1)
        }
        guard let viewToLens1 else { return nil }
        func lens(_ slot: Slot, _ index: Int, _ viewToLens: Mat3) -> Lens {
            Lens(cx: slot[3]! + Double(index) * width, cy: slot[4]!,
                 yaw: slot[12] ?? 0, pitch: slot[13] ?? 0, roll: slot[14] ?? 0,
                 fx: slot[1], fy: slot[2],
                 k1: slot[5]!, k2: slot[6]!, k3: slot[7]!, k4: slot[8]!, k5: slot[15] ?? 0,
                 viewToLens: viewToLens)
        }
        return LensCalibration(
            model: .kannalaBrandt, lenses: [lens(lens0, 0, viewToLens0), lens(lens1, 1, viewToLens1)], canvasSquare: width,
            serial: serial, cameraModel: cameraModel, source: .file,
            maxTheta: LensProjection.djiMaxTheta, blendStart: LensProjection.djiBlendStart, blendEnd: LensProjection.djiBlendEnd
        )
    }
}
