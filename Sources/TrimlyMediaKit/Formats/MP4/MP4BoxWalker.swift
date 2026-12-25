//
//  MP4BoxWalker.swift
//  TrimlyMediaKit
//
//  Finds boxes of a file by their headers, so that a reader asks the byte
//  source for the one box it needs instead of for its whole parent. A moov of
//  a long recording is megabytes of sample tables, most of them the video
//  tracks' own; the sv3d probe wants one sample description and the motion
//  readers one metadata track. Reads go through the same
//  `MediaByteSource` as every other probe read, a window at a time, so a
//  network file pays one round trip per window and a local one a `pread`.
//
//  Pure logic: Foundation only.
//

import Foundation

/// A box located by its range in the file: its type, where it starts, the
/// length of its header and where it ends (clipped to the file).
package nonisolated struct MP4BoxRange: Hashable, Sendable {
    package init(type: String, offset: Int64, headerLength: Int, end: Int64) {
        self.type = type
        self.offset = offset
        self.headerLength = headerLength
        self.end = end
    }

    package var type: String
    package var offset: Int64
    package var headerLength: Int
    package var end: Int64

    package var size: Int64 { end - offset }
    package var payload: Range<Int64> { (offset + Int64(headerLength))..<end }
}

/// The boxes that say what a track is, found by header reads alone: the
/// children of its trak, of its mdia and of its stbl, and the handler and the
/// sample description among them.
package nonisolated struct MP4TrackBoxes: Sendable {
    package var trak: MP4BoxRange
    package var children: [MP4BoxRange] = []
    package var mediaChildren: [MP4BoxRange] = []
    /// The stbl, and its children up to the sample description: all a reader
    /// that only tells tracks apart needs (`MP4BoxWalker.children(in:)` lists
    /// the rest).
    package var stbl: MP4BoxRange?
    package var tableChildren: [MP4BoxRange] = []

    package var hdlr: MP4BoxRange? { mediaChildren.first { $0.type == "hdlr" } }
    package var mdhd: MP4BoxRange? { mediaChildren.first { $0.type == "mdhd" } }
    package var stsd: MP4BoxRange? { tableChildren.first { $0.type == "stsd" } }
}

package nonisolated struct MP4BoxWalker {
    /// Bytes read at once for a header: a small box and its neighbours come
    /// out of one read.
    package static let windowLength = 4 * 1024
    /// Most children listed of one box: a camera's moov has about ten tracks.
    package static let maxChildren = 256
    private static let maxPrefixChildren = 64

    package let source: any MediaByteSource
    private var window: [UInt8] = []
    private var windowOffset: Int64 = 0
    private var windowReachesEnd = false

    package init(source: any MediaByteSource) {
        self.source = source
    }

    /// The boxes directly inside `range`, in order, stopping at a damaged
    /// header, a size that leaves the range, bytes that are no box (a type
    /// that is not printable ASCII) and after `limit` boxes. A box that runs
    /// to the end of the range (size 0) ends it. With `stopAfter`, the walk
    /// ends after the first box of that type: the headers beyond it are not read.
    package mutating func children(in range: Range<Int64>, limit: Int = maxChildren, stopAfter: String? = nil) throws -> [MP4BoxRange] {
        var result: [MP4BoxRange] = []
        let upper = min(range.upperBound, source.length)
        var offset = max(0, range.lowerBound)
        while offset + 8 <= upper, result.count < limit {
            let header = try bytes(at: offset, count: 16)
            guard header.count >= 8, MP4Bytes.isPrintableType(header, 4) else { break }
            var size = Int64(MP4Bytes.u32(header, 0))
            var headerLength = 8
            if size == 1 {
                guard header.count >= 16 else { break }
                let large = MP4Bytes.u64(header, 8)
                guard large <= UInt64(Int64.max) else { break }
                size = Int64(large)
                headerLength = 16
            } else if size == 0 {
                size = upper - offset
            }
            guard size >= Int64(headerLength), size <= upper - offset else { break }
            let box = MP4BoxRange(type: MP4Bytes.fourCC(header, 4), offset: offset, headerLength: headerLength, end: offset + size)
            result.append(box)
            if box.type == stopAfter { break }
            offset += size
        }
        return result
    }

    /// The boxes that identify the track `trak`, nothing read but headers
    /// (those of the stbl only as far as its sample description).
    package mutating func trackBoxes(_ trak: MP4BoxRange) throws -> MP4TrackBoxes {
        var boxes = MP4TrackBoxes(trak: trak)
        boxes.children = try children(in: trak.payload, limit: Self.maxPrefixChildren)
        guard let mdia = boxes.children.first(where: { $0.type == "mdia" }) else { return boxes }
        boxes.mediaChildren = try children(in: mdia.payload, limit: Self.maxPrefixChildren)
        guard let minf = boxes.mediaChildren.first(where: { $0.type == "minf" }) else { return boxes }
        let minfChildren = try children(in: minf.payload, limit: Self.maxPrefixChildren)
        guard let stbl = minfChildren.first(where: { $0.type == "stbl" }) else { return boxes }
        boxes.stbl = stbl
        boxes.tableChildren = try children(in: stbl.payload, limit: Self.maxPrefixChildren, stopAfter: "stsd")
        return boxes
    }

    /// The whole box, header included, when it is at most `maxBytes` long and
    /// the file has all of it; else nil.
    package mutating func read(_ box: MP4BoxRange, maxBytes: Int) throws -> [UInt8]? {
        guard box.size >= 0, box.size <= Int64(maxBytes) else { return nil }
        let result = try bytes(at: box.offset, count: Int(box.size), exact: true)
        return result.count == Int(box.size) ? result : nil
    }

    /// The first `count` bytes of `box` (fewer when it is shorter, or the file ends).
    package mutating func prefix(of box: MP4BoxRange, count: Int) throws -> [UInt8] {
        try bytes(at: box.offset, count: Int(min(box.size, Int64(max(0, count)))), exact: true)
    }

    /// At most `count` bytes from `offset`: from the window last read when it
    /// holds them, else read. A header read fills a window (its neighbours are
    /// the next headers); a read of a box's own bytes (`exact`), or one larger
    /// than a window, takes just what it asks for and leaves the window alone.
    private mutating func bytes(at offset: Int64, count: Int, exact: Bool = false) throws -> [UInt8] {
        guard count > 0, offset >= 0 else { return [] }
        let local = offset - windowOffset
        if local >= 0, local <= Int64(window.count), Int(local) + count <= window.count || windowReachesEnd {
            let start = Int(local)
            return Array(window[start..<min(start + count, window.count)])
        }
        if exact || count > Self.windowLength {
            return [UInt8](try source.read(at: offset, count: count))
        }
        let data = [UInt8](try source.read(at: offset, count: Self.windowLength))
        window = data.count > Self.windowLength ? Array(data[0..<Self.windowLength]) : data
        windowOffset = offset
        windowReachesEnd = window.count < Self.windowLength
        return Array(window[0..<min(count, window.count)])
    }
}
