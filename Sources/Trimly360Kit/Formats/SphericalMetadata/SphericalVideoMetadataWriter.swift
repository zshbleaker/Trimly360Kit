//
//  SphericalVideoMetadataWriter.swift
//  Trimly360Kit
//
//  Writes Spherical Video V2 boxes into a moov box, so that players recognise a
//  finished equirectangular file as 360°. It takes a file whose moov follows its
//  media data (what AVAssetWriter writes), inserts the two boxes after the
//  required decoder configuration of the first visual sample entry and before
//  clap / pasp, fixes every parent size on the way down, and never touches a byte
//  before the moov: chunk offsets stay right.
//
//  AVFoundation reads a projection from these boxes only when the asset is opened
//  with `AVURLAssetShouldParseExternalSphericalTagsKey`. A file whose format
//  description declares the projection natively needs the VideoToolbox
//  compression property at encoding time, which no box can add afterwards.
//

@_spi(Trimly360Kit) import TrimlyMediaKit
import Foundation

/// Makes Spherical Video V2 boxes and puts them into the movie box of a file.
///
/// It works on bytes in memory and writes no file. To tag a finished file, list
/// its boxes with ``MP4Container/topLevelBoxes(_:)``, find the
/// movie box with ``MP4Container/rewritableMoov(in:fileLength:)``, read it, rewrite it with
/// ``injecting(intoMoovBox:bounds:stereo:tool:)``, and write the result and
/// whatever followed the box back at its offset. The caller keeps the old bytes
/// until the write has succeeded.
public nonisolated enum SphericalVideoMetadataWriter {
    private static let visualSampleEntries: Set<String> = [
        "avc1", "avc3", "hvc1", "hev1", "dvh1", "dvhe", "av01", "vp08", "vp09", "mp4v",
        "apch", "apcn", "apcs", "apco", "ap4h", "ap4x"
    ]
    private static let decoderConfigurations: Set<String> = ["hvcC", "avcC", "av1C", "vpcC"]
    private static let visualSampleEntryLength = 78

    /// A whole `st3d` box.
    public static func st3dBox(stereo: StereoMode) -> Data {
        Data(MP4Bytes.fullBox("st3d", [UInt8(stereo.rawValue)]))
    }

    /// A whole `sv3d` box for an equirectangular picture, with a pose of zero.
    ///
    /// - Parameters:
    ///   - bounds: What the picture leaves out of the sphere. A fraction is
    ///     stored in steps of 2⁻³² and clamped to 0 … 1.
    ///   - tool: The name of the software that writes the file (`svhd`).
    public static func sv3dBox(bounds: EquirectBounds, tool: String) -> Data {
        func fixed(_ fraction: Double) -> UInt32 {
            UInt32(min(max((fraction * 4_294_967_296).rounded(), 0), 4_294_967_295))
        }
        let svhd = MP4Bytes.fullBox("svhd", Array(tool.utf8) + [0])
        let prhd = MP4Bytes.fullBox("prhd", [UInt8](repeating: 0, count: 12))
        let equi = MP4Bytes.fullBox("equi", MP4Bytes.bytes(fixed(bounds.top)) + MP4Bytes.bytes(fixed(bounds.bottom)) + MP4Bytes.bytes(fixed(bounds.left)) + MP4Bytes.bytes(fixed(bounds.right)))
        return Data(MP4Bytes.box("sv3d", svhd + MP4Bytes.box("proj", prhd + equi)))
    }

    /// `file` with st3d and sv3d inserted into its first visual sample entry,
    /// right after the decoder configuration (hvcC / avcC / av1C / vpcC) and
    /// before the optional boxes (clap, pasp), every box on the path resized.
    /// The moov must follow every mdat (nothing before it is touched, so the
    /// chunk offsets stay right); a file already tagged, or without a visual
    /// sample entry, is refused.
    static func injecting(into file: Data, bounds: EquirectBounds, stereo: StereoMode, tool: String) throws -> Data {
        let boxes = try MP4Container.topLevelBoxes(MediaDataSource(file))
        let moov = try MP4Container.rewritableMoov(in: boxes, fileLength: Int64(file.count))
        let moovEnd = Int(moov.offset + moov.size!)
        let rewritten = try injecting(intoMoovBox: file.subdata(in: Int(moov.offset)..<moovEnd), bounds: bounds, stereo: stereo, tool: tool)
        return file.prefix(Int(moov.offset)) + rewritten + file.suffix(from: moovEnd)
    }

    /// A movie box with `st3d` and `sv3d` boxes in the first video track.
    ///
    /// They go right after the decoder configuration of the first visual sample
    /// entry; everything else stays as it was, but for the sizes of the boxes
    /// around it.
    ///
    /// - Parameters:
    ///   - moovBox: The whole box, header included.
    ///   - bounds: What the picture leaves out of the sphere.
    ///   - stereo: How the frame holds its eyes.
    ///   - tool: The name of the software that writes the file.
    /// - Returns: The new box, header included, longer than the old one.
    /// - Throws: ``MP4WriteError``.
    public static func injecting(intoMoovBox moovBox: Data, bounds: EquirectBounds, stereo: StereoMode, tool: String) throws -> Data {
        try applying(
            SphericalVideoTags(stereo: st3dBox(stereo: stereo), projection: sv3dBox(bounds: bounds, tool: tool)),
            toMoovBox: moovBox,
            rejectTagged: true
        )
    }

    /// A movie box with the boxes of another file's video track, for a copy that
    /// lost them.
    ///
    /// An `st3d` or `sv3d` box that is already there is kept and the one in
    /// `tags` left out. An existing V1 UUID is also preserved.
    ///
    /// - Parameters:
    ///   - tags: What ``SphericalVideoMetadataReader/readTags(_:)`` found in the
    ///     original.
    ///   - moovBox: The whole box, header included.
    /// - Returns: The new box, header included.
    /// - Throws: ``MP4WriteError``.
    public static func restoring(_ tags: SphericalVideoTags, toMoovBox moovBox: Data) throws -> Data {
        try applying(tags, toMoovBox: moovBox, rejectTagged: false)
    }

    /// For MP4Container.rewriteTail, skip writing when all tags are present.
    public static func restoringMissing(_ tags: SphericalVideoTags, toMoovBox box: Data) throws -> Data? {
        guard tags.stereo != nil || tags.projection != nil || tags.legacy != nil else { return nil }
        let result = try restoring(tags, toMoovBox: box)
        return result.count == box.count ? nil : result
    }

    private static func applying(
        _ tags: SphericalVideoTags, toMoovBox moovBox: Data, rejectTagged: Bool
    ) throws -> Data {
        let bytes = [UInt8](moovBox)
        guard bytes.count >= 8 else { throw MP4WriteError.malformed }
        let headerLength = MP4Bytes.u32(bytes, 0) == 1 ? 16 : 8
        guard bytes.count >= headerLength, MP4Bytes.fourCC(bytes, 4) == "moov" else { throw MP4WriteError.malformed }
        var injected = 0
        let rewritten = try rewrite(
            Array(bytes[headerLength...]),
            tags: tags, rejectTagged: rejectTagged,
            injected: &injected
        )
        guard injected == 1 else { throw MP4WriteError.noVisualSampleEntry }
        if headerLength == 16 {
            let size = UInt64(16 + rewritten.count)
            return Data(MP4Bytes.bytes(1) + Array("moov".utf8) + MP4Bytes.bytes(UInt32(size >> 32)) + MP4Bytes.bytes(UInt32(size & 0xFFFF_FFFF)) + rewritten)
        }
        return Data(MP4Bytes.box("moov", rewritten))
    }

    /// Rewrite the ancestors of the first video sample entry, preserving the
    /// other boxes. A V1 UUID belongs directly in the video track.
    private static func rewrite(
        _ payload: [UInt8], tags: SphericalVideoTags, rejectTagged: Bool, injected: inout Int
    ) throws -> [UInt8] {
        var output: [UInt8] = []
        let boxes = MP4Bytes.boxes(payload, start: 0, end: payload.count)
        var consumed = 0
        for box in boxes {
            consumed = box.end
            let body = Array(payload[box.payloadStart..<box.end])
            let newBody: [UInt8]
            switch box.type {
            case "trak":
                let before = injected
                let track = try rewrite(body, tags: tags, rejectTagged: rejectTagged, injected: &injected)
                let needsLegacy = injected > before && tags.legacy != nil &&
                    !MP4Bytes.boxes(body, start: 0, end: body.count).contains {
                        $0.type == "uuid" && SphericalVideoMetadataReader.isSphericalV1(body, $0)
                    }
                newBody = needsLegacy ? track + (tags.legacy.map { [UInt8]($0) } ?? []) : track
            case "mdia", "minf", "stbl":
                newBody = try rewrite(body, tags: tags, rejectTagged: rejectTagged, injected: &injected)
            case "stsd":
                guard body.count >= 8 else { throw MP4WriteError.malformed }
                newBody = Array(body[0..<8]) + (try rewrite(
                    Array(body[8...]), tags: tags, rejectTagged: rejectTagged, injected: &injected
                ))
            case _ where visualSampleEntries.contains(box.type) && injected == 0:
                guard body.count >= visualSampleEntryLength else { throw MP4WriteError.malformed }
                let children = Array(body[visualSampleEntryLength...])
                let childBoxes = MP4Bytes.boxes(children, start: 0, end: children.count)
                let existing = Set(childBoxes.map(\.type))
                if rejectTagged && (existing.contains("sv3d") || existing.contains("st3d")) {
                    throw MP4WriteError.alreadyTagged
                }
                let stereo = existing.contains("st3d") ? nil : tags.stereo
                let projection = existing.contains("sv3d") ? nil : tags.projection
                let insert = [UInt8](stereo ?? Data()) + [UInt8](projection ?? Data())
                // The RFC places these before optional boxes such as clap / pasp: right after the required configuration
                let at = childBoxes.first { decoderConfigurations.contains($0.type) }?.end ?? 0
                newBody = Array(body[0..<visualSampleEntryLength]) + Array(children[0..<at]) + insert + Array(children[at...])
                injected += 1
            default:
                newBody = body
            }
            // The box header is written back at the width it had
            if box.payloadStart - box.start == 16 {
                let size = UInt64(16 + newBody.count)
                output += MP4Bytes.bytes(1) + Array(box.type.utf8) + MP4Bytes.bytes(UInt32(size >> 32)) + MP4Bytes.bytes(UInt32(size & 0xFFFF_FFFF)) + newBody
            } else {
                output += MP4Bytes.box(box.type, newBody)
            }
        }
        // Bytes no box accounted for (padding, a damaged tail) are kept as they were
        output += payload[consumed...]
        return output
    }
}
