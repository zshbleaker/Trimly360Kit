//
//  SphericalVideoMetadataReader.swift
//  Trimly360Kit
//
//  Reads Spherical Video V2 (`st3d`, `sv3d/svhd/proj/{prhd, equi, cbmp, mshp}`
//  in the sample entry of the video track) and V1 (a `uuid` box of XML in the
//  track). It walks the top-level boxes a header at a time to the moov box, which
//  is at the head of a file written for streaming and at the end of one a camera
//  recorded, then walks its child boxes to the video track and reads only that
//  track's sample description, whatever the moov's size (`MP4BoxWalker`). After
//  raw360-formats `lib/src/spherical_probe.dart` (MIT, see
//  THIRD_PARTY_NOTICES.md).
//

import Foundation

/// Reads the Spherical Video metadata of an MP4 or MOV file, without needing its
/// tracks.
///
/// Every function reads synchronously on the calling thread: call it where
/// blocking is allowed. Metadata that cannot be parsed counts as missing.
///
/// ``SphericalProbeRequest/inspect(reading:cameras:)`` reads the same metadata
/// itself; do not call both for one file.
public nonisolated enum SphericalVideoMetadataReader {
    private static let chunkLength = 64 * 1024
    /// What is read of one track: its handler, its sample description (the
    /// entry with st3d / sv3d; a mesh projection is the large one) and the
    /// uuid boxes beside its mdia (Spherical Video V1's XML is about 1 KB).
    private static let maxHandlerLength = 4 * 1024
    private static let maxSampleDescriptionLength = 1024 * 1024
    private static let maxUUIDLength = 256 * 1024
    private static let maxUUIDBoxes = 8
    /// The uuid of the Spherical Video V1 box: ffcc8263-f855-4a93-8814-587a02521fdd.
    private static let sphericalV1UUID: [UInt8] = [0xFF, 0xCC, 0x82, 0x63, 0xF8, 0x55, 0x4A, 0x93, 0x88, 0x14, 0x58, 0x7A, 0x02, 0x52, 0x1F, 0xDD]
    private static let visualSampleEntries: Set<String> = ["avc1", "avc3", "hvc1", "hev1", "dvh1", "dvhe", "av01", "vp08", "vp09", "mp4v"]
    private static let visualSampleEntryLength = 78

    /// Most top-level boxes listed.
    private static let maxBoxes = 64

    /// The top-level boxes of the file in order, at most 64: the first 64 KiB in
    /// one read, then a header read each.
    ///
    /// Stops at a box that runs to the end of the file, at a damaged header,
    /// and at bytes that are no box: a type that is not printable ASCII, such
    /// as the bare trailer an Insta360 X3 appends after its moov box.
    ///
    /// - Throws: The errors of `source` as they are.
    public static func topLevelBoxes(_ source: any SphericalByteSource) throws -> [TopLevelBox] {
        var walk = TopLevelWalk(source: source)
        var boxes: [TopLevelBox] = []
        var offset: Int64 = 0
        while boxes.count < maxBoxes {
            let bytes = try walk.bytes(at: offset, count: 16, readAtLeast: boxes.isEmpty ? chunkLength : 16)
            guard let header = header(bytes), MP4Bytes.isPrintableType(bytes, 4) else { break }
            if header.size != 0, header.size < Int64(header.headerLength) { break }
            boxes.append(TopLevelBox(type: header.type, offset: offset, size: header.size == 0 ? nil : header.size, headerLength: header.headerLength))
            if header.size == 0 { break }
            offset += header.size
        }
        return boxes
    }

    /// The spherical metadata of the first video track.
    ///
    /// Walks to the movie box and through it by headers, and reads only that
    /// track's handler, sample description and `uuid` boxes, not the movie box
    /// as a whole, which is megabytes for a long recording.
    ///
    /// - Returns: Nil when the file is not an MP4, has no movie box, or declares
    ///   nothing.
    /// - Throws: The errors of `source` as they are.
    public static func read(_ source: any SphericalByteSource) throws -> SphericalVideoMetadata? {
        guard let (bytes, track) = try firstVideoTrack(in: source),
              let metadata = videoTrackMetadata(bytes, track), !metadata.isEmpty else { return nil }
        return metadata
    }

    /// The metadata boxes of the first video track as they are in the file, for
    /// ``SphericalVideoMetadataWriter/restoring(_:toMoovBox:)``.
    ///
    /// - Returns: The boxes; all nil when the file has none.
    /// - Throws: The errors of `source` as they are.
    public static func readTags(_ source: any SphericalByteSource) throws -> SphericalVideoTags {
        guard let (bytes, track) = try firstVideoTrack(in: source) else { return SphericalVideoTags() }
        let children = MP4Bytes.boxes(bytes, start: track.payloadStart, end: track.end)
        let entry = children.first(where: { $0.type == "mdia" }).flatMap { media in
            sampleEntry(bytes, MP4Bytes.boxes(bytes, start: media.payloadStart, end: media.end))
        }
        let extensions = entry.map {
            MP4Bytes.boxes(bytes, start: $0.payloadStart + visualSampleEntryLength, end: $0.end)
        } ?? []
        func data(_ box: MP4Bytes.Box?) -> Data? {
            box.map { Data(bytes[$0.start..<$0.end]) }
        }
        return SphericalVideoTags(
            stereo: data(extensions.first { $0.type == "st3d" }),
            projection: data(extensions.first { $0.type == "sv3d" }),
            legacy: data(children.first { $0.type == "uuid" && isSphericalV1(bytes, $0) })
        )
    }

    private static func firstVideoTrack(in source: SphericalByteSource) throws -> ([UInt8], MP4Bytes.Box)? {
        guard let moov = try moovRange(source) else { return nil }
        var walker = MP4BoxWalker(source: source)
        for trak in try walker.children(in: moov.payload) where trak.type == "trak" {
            let boxes = try walker.trackBoxes(trak)
            var parts: [UInt8] = []
            if let hdlr = boxes.hdlr, let bytes = try walker.read(hdlr, maxBytes: maxHandlerLength) { parts += bytes }
            if let stsd = boxes.stsd, let bytes = try walker.read(stsd, maxBytes: maxSampleDescriptionLength) {
                parts += MP4Bytes.box("minf", MP4Bytes.box("stbl", bytes))
            }
            var track = MP4Bytes.box("mdia", parts)
            var uuids = 0
            for uuid in boxes.children where uuid.type == "uuid" && uuids < maxUUIDBoxes {
                uuids += 1
                if let bytes = try walker.read(uuid, maxBytes: maxUUIDLength) { track += bytes }
            }
            let bytes = MP4Bytes.box("trak", track)
            let box = MP4Bytes.boxes(bytes, start: 0, end: bytes.count)[0]
            guard videoTrackMetadata(bytes, box) != nil else { continue }
            return (bytes, box)
        }
        return nil
    }

    /// The moov box of the file, located without reading any of it: found
    /// among the top-level boxes, its end clipped to the file.
    static func moovRange(_ source: SphericalByteSource) throws -> MP4BoxRange? {
        guard let moov = try topLevelBoxes(source).first(where: { $0.type == "moov" }) else { return nil }
        let remaining = source.length - moov.offset
        guard remaining >= Int64(moov.headerLength) else { return nil }
        let size = min(moov.size ?? remaining, remaining)
        guard size >= Int64(moov.headerLength) else { return nil }
        return MP4BoxRange(type: "moov", offset: moov.offset, headerLength: moov.headerLength, end: moov.offset + size)
    }

    /// The metadata in the payload of a moov box: the sample entry (st3d,
    /// sv3d) and the uuid box of the first video track.
    static func parse(moov: Data) -> SphericalVideoMetadata? {
        let bytes = [UInt8](moov)
        for trak in MP4Bytes.boxes(bytes, start: 0, end: bytes.count) where trak.type == "trak" {
            guard let metadata = videoTrackMetadata(bytes, trak) else { continue }
            return metadata.isEmpty ? nil : metadata
        }
        return nil
    }

    /// The metadata of the track `trak` of `bytes`; nil when it is not a video track.
    private static func videoTrackMetadata(_ bytes: [UInt8], _ trak: MP4Bytes.Box) -> SphericalVideoMetadata? {
        let children = MP4Bytes.boxes(bytes, start: trak.payloadStart, end: trak.end)
        guard let mdia = children.first(where: { $0.type == "mdia" }) else { return nil }
        let mediaChildren = MP4Bytes.boxes(bytes, start: mdia.payloadStart, end: mdia.end)
        let entry = sampleEntry(bytes, mediaChildren)
        let isVideo = mediaChildren.first { $0.type == "hdlr" }.map { handlerType(bytes, $0) == "vide" } ?? false
        guard isVideo || entry.map({ visualSampleEntries.contains($0.type) }) == true else { return nil }
        var metadata = SphericalVideoMetadata()
        if let entry, entry.end - entry.payloadStart >= visualSampleEntryLength {
            for child in MP4Bytes.boxes(bytes, start: entry.payloadStart + visualSampleEntryLength, end: entry.end) {
                switch child.type {
                case "st3d": metadata.stereo = stereoMode(bytes, child) ?? metadata.stereo
                case "sv3d": metadata.projection = projection(bytes, child) ?? metadata.projection
                default: break
                }
            }
        }
        if let uuid = children.first(where: { $0.type == "uuid" && isSphericalV1(bytes, $0) }) {
            let v1 = parseSphericalV1(bytes, uuid)
            metadata.isSphericalV1 = v1.isSphericalV1
            metadata.stereo = metadata.stereo ?? v1.stereo
            metadata.projection = metadata.projection ?? v1.projection
        }
        return metadata
    }

    // MARK: - Walking

    private struct Header {
        var size: Int64
        var type: String
        var headerLength: Int
    }

    private static func header(_ bytes: [UInt8]) -> Header? {
        guard bytes.count >= 8 else { return nil }
        let size = MP4Bytes.u32(bytes, 0)
        let type = MP4Bytes.fourCC(bytes, 4)
        if size != 1 { return Header(size: Int64(size), type: type, headerLength: 8) }
        guard bytes.count >= 16 else { return nil }
        let large = MP4Bytes.u64(bytes, 8)
        guard large <= UInt64(Int64.max) else { return nil }
        return Header(size: Int64(large), type: type, headerLength: 16)
    }

    /// Reads a file a chunk at a time: a request inside the last chunk read
    /// costs nothing.
    private struct TopLevelWalk {
        let source: SphericalByteSource
        private var chunk: [UInt8] = []
        private var chunkOffset: Int64 = 0
        private var chunkReachesEnd = false

        init(source: SphericalByteSource) { self.source = source }

        /// At most `count` bytes from `offset`, from the last bytes read when
        /// they hold them, else read with at least `readAtLeast` bytes.
        mutating func bytes(at offset: Int64, count: Int, readAtLeast: Int) throws -> [UInt8] {
            let local = offset - chunkOffset
            if local >= 0, local <= Int64(chunk.count), Int(local) + count <= chunk.count || chunkReachesEnd {
                let start = Int(local)
                return Array(chunk[start..<min(start + count, chunk.count)])
            }
            let requested = max(count, readAtLeast)
            let bytes = [UInt8](try source.read(at: offset, count: requested))
            chunk = bytes.count > requested ? Array(bytes[0..<requested]) : bytes
            chunkOffset = offset
            chunkReachesEnd = chunk.count < requested
            return Array(chunk[0..<min(count, chunk.count)])
        }
    }

    // MARK: - Parsing

    private static func handlerType(_ bytes: [UInt8], _ hdlr: MP4Bytes.Box) -> String? {
        guard hdlr.payloadStart + 12 <= hdlr.end else { return nil }
        return MP4Bytes.fourCC(bytes, hdlr.payloadStart + 8)
    }

    /// The first sample entry of the track: stbl/stsd, version and flags,
    /// an entry count, then the entries.
    private static func sampleEntry(_ bytes: [UInt8], _ mediaChildren: [MP4Bytes.Box]) -> MP4Bytes.Box? {
        guard let minf = mediaChildren.first(where: { $0.type == "minf" }),
              let stbl = MP4Bytes.boxes(bytes, start: minf.payloadStart, end: minf.end).first(where: { $0.type == "stbl" }),
              let stsd = MP4Bytes.boxes(bytes, start: stbl.payloadStart, end: stbl.end).first(where: { $0.type == "stsd" }),
              stsd.payloadStart + 8 <= stsd.end else { return nil }
        return MP4Bytes.boxes(bytes, start: stsd.payloadStart + 8, end: stsd.end).first
    }

    /// Version and flags, then stereo_mode. Other modes are not known.
    private static func stereoMode(_ bytes: [UInt8], _ st3d: MP4Bytes.Box) -> StereoMode? {
        guard st3d.payloadStart + 5 <= st3d.end else { return nil }
        return StereoMode(rawValue: Int(bytes[st3d.payloadStart + 4]))
    }

    /// sv3d/proj: an equirectangular projection (equi) with its bounds, a
    /// mesh (mshp, which VR180 cameras write) or a cube map (cbmp). Nil when
    /// the box does not say, truncated for example.
    private static func projection(_ bytes: [UInt8], _ sv3d: MP4Bytes.Box) -> SphericalVideoMetadata.Projection? {
        guard let proj = MP4Bytes.boxes(bytes, start: sv3d.payloadStart, end: sv3d.end).first(where: { $0.type == "proj" }) else { return nil }
        for box in MP4Bytes.boxes(bytes, start: proj.payloadStart, end: proj.end) {
            switch box.type {
            case "mshp": return .mesh
            case "cbmp": return .cubemap
            case "equi":
                // Version and flags, then the bounds cropped from the top, bottom, left and right edges, 0.32 fixed point
                guard box.payloadStart + 20 <= box.end else { return nil }
                func fraction(_ at: Int) -> Double { Double(MP4Bytes.u32(bytes, box.payloadStart + at)) / 4_294_967_296 }
                return .equirectangular(EquirectBounds(declaredTop: fraction(4), bottom: fraction(8), left: fraction(12), right: fraction(16)))
            default: continue
            }
        }
        return nil
    }

    private static func isSphericalV1(_ bytes: [UInt8], _ uuid: MP4Bytes.Box) -> Bool {
        guard uuid.payloadStart + 16 <= uuid.end else { return false }
        return bytes[uuid.payloadStart..<(uuid.payloadStart + 16)].elementsEqual(sphericalV1UUID)
    }

    /// The XML of Spherical Video V1: GSpherical:Spherical, StereoMode, and a
    /// crop in the same pixel tags as GPano.
    private static func parseSphericalV1(_ bytes: [UInt8], _ uuid: MP4Bytes.Box) -> SphericalVideoMetadata {
        let xml = String(decoding: bytes[(uuid.payloadStart + 16)..<uuid.end], as: UTF8.self)
        func tag(_ name: String) -> String? {
            guard let open = xml.range(of: "<GSpherical:\(name)>"), let close = xml.range(of: "</GSpherical:\(name)>", range: open.upperBound..<xml.endIndex) else { return nil }
            return xml[open.upperBound..<close.lowerBound].trimmingCharacters(in: .whitespacesAndNewlines)
        }
        var metadata = SphericalVideoMetadata()
        metadata.isSphericalV1 = tag("Spherical")?.lowercased() == "true"
        switch tag("StereoMode")?.lowercased() {
        case "mono": metadata.stereo = .mono
        case "top-bottom": metadata.stereo = .topBottom
        case "left-right": metadata.stereo = .leftRight
        default: break
        }
        guard metadata.isSphericalV1 else { return metadata }
        if let cropped = tag("CroppedAreaImageWidthPixels").flatMap(Double.init),
           let full = tag("FullPanoWidthPixels").flatMap(Double.init), full > 0, cropped > 0, cropped < full {
            let side = (1 - cropped / full) / 2
            metadata.projection = .equirectangular(EquirectBounds(declaredTop: 0, bottom: 0, left: side, right: side))
        } else {
            metadata.projection = .equirectangular(.full)
        }
        return metadata
    }
}
