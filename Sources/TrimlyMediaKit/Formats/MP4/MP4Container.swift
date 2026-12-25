import Foundation

/// Synchronous operations on the outer boxes of a QuickTime or MP4 file.
public nonisolated enum MP4Container {
    private static let chunkLength = 64 * 1024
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
    public static func topLevelBoxes(_ source: any MediaByteSource) throws -> [TopLevelBox] {
        var walk = TopLevelWalk(source: source)
        var boxes: [TopLevelBox] = []
        var offset: Int64 = 0
        while boxes.count < maxBoxes {
            let bytes = try walk.bytes(at: offset, count: 16, readAtLeast: boxes.isEmpty ? chunkLength : 16)
            guard let header = header(bytes), MP4Bytes.isPrintableType(bytes, 4) else { break }
            if header.size != 0, header.size < Int64(header.headerLength) { break }
            boxes.append(TopLevelBox(type: header.type, offset: offset, size: header.size == 0 ? nil : header.size, headerLength: header.headerLength))
            if header.size == 0 { break }
            guard header.size <= Int64.max - offset else { break }
            offset += header.size
        }
        return boxes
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
        let source: MediaByteSource
        private var chunk: [UInt8] = []
        private var chunkOffset: Int64 = 0
        private var chunkReachesEnd = false

        init(source: MediaByteSource) { self.source = source }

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

    /// The movie box that may be rewritten in a file: present, after every `mdat`
    /// box, so that no chunk offset moves, and with a known size.
    ///
    /// - Parameters:
    ///   - boxes: The top-level boxes of the file.
    ///   - fileLength: The length of the file in bytes. It gives the size of a
    ///     box that runs to the end of the file.
    /// - Returns: The box; its ``TopLevelBox/size`` is never nil.
    /// - Throws: ``MP4WriteError``.
    public static func rewritableMoov(in boxes: [TopLevelBox], fileLength: Int64) throws -> TopLevelBox {
        guard var moov = boxes.first(where: { $0.type == "moov" }) else { throw MP4WriteError.noMoov }
        guard boxes.allSatisfy({ $0.type != "mdat" || $0.offset < moov.offset }) else { throw MP4WriteError.moovBeforeMediaData }
        guard fileLength >= moov.offset else { throw MP4WriteError.malformed }
        let size = moov.size ?? (fileLength - moov.offset)
        guard size >= Int64(moov.headerLength), size <= fileLength - moov.offset else { throw MP4WriteError.malformed }
        moov.size = size
        return moov
    }

    /// Replaces the movie box at the file's tail with what `rewrite` makes of
    /// it; nil leaves the file untouched, and the result says which it was.
    /// Run on a blocking queue with exclusive write access. A failed write
    /// triggers a best-effort restoration of the original tail.
    @discardableResult
    public static func rewriteTail(at url: URL, rewrite: (Data) throws -> Data?) throws -> Bool {
        let source = try LocalMediaByteSource(url: url)
        let boxes = try topLevelBoxes(source)
        let moov = try rewritableMoov(in: boxes, fileLength: source.length)
        let moovEnd = moov.offset + moov.size!
        let originalTail = try source.read(at: moov.offset, count: Int(source.length - moov.offset))
        guard Int64(originalTail.count) == source.length - moov.offset else { throw CocoaError(.fileReadCorruptFile) }
        let moovLength = Int(moovEnd - moov.offset)
        guard let rewritten = try rewrite(originalTail.prefix(moovLength)) else { return false }
        let newTail = rewritten + originalTail.suffix(from: moovLength)

        let handle = try FileHandle(forUpdating: url)
        defer { try? handle.close() }
        do {
            try write(newTail, at: moov.offset, to: handle)
        } catch {
            try? write(originalTail, at: moov.offset, to: handle)
            throw error
        }
        return true
    }

    private static func write(_ tail: Data, at offset: Int64, to handle: FileHandle) throws {
        try handle.seek(toOffset: UInt64(offset))
        try handle.write(contentsOf: tail)
        try handle.truncate(atOffset: UInt64(offset) + UInt64(tail.count))
        try handle.synchronize()
    }
}
