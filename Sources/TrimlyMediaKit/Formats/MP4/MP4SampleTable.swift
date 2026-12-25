//
//  MP4SampleTable.swift
//  TrimlyMediaKit
//
//  Where the samples of a timed-metadata track sit in an MP4, and when they
//  play: the track found by its sample entry (`gpmd`, `djmd` — never by
//  stream index: audio and other data tracks sit between them), its stsc for
//  samples per chunk, stco / co64 for the chunks' absolute offsets, stsz for
//  sizes and stts for source times. The sample bytes are the caller's to read.
//
//  Only the one track is read, never the moov as a whole: the moov of a long
//  recording is megabytes, mostly the video tracks' own tables, and the metadata
//  track's tables are small. The children of the moov are walked by header
//  (`MP4BoxWalker`), the tracks told apart by their sample description, and the
//  matching trak read once, up to `maxTrackLength`. `firstSamples` reads only
//  the heads of its tables.
//
//  Pure logic: Foundation only.
//

import Foundation

package nonisolated enum MP4SampleTable {
    package nonisolated struct Sample: Equatable, Sendable {
        package var offset: UInt64
        package var size: Int
        /// Source seconds.
        package var time: Double
        package var duration: Double
    }

    /// The most bytes read of one track box. A metadata track costs about 16
    /// bytes a sample (stsz 4, stco 4 or co64 8, stts and stsc small): 32 MiB
    /// is two million frames, 11 hours at 50 fps, past any file a camera
    /// writes, and the decoded table is bounded by `samples`' own 10 million.
    package static let maxTrackLength = 32 * 1024 * 1024
    /// The most bytes of a sample description read to tell its track.
    private static let maxSampleDescriptionLength = 64 * 1024
    /// Most entries of stsc and stts read from the head of a table.
    private static let maxHeadEntries = 64

    /// The samples of the first track whose sample description has an entry
    /// of type `entry`, read from `source` (see the type's note): in time
    /// order, every one when `maxSamples` allows, else every n-th. Empty
    /// without a moov or such a track. A moov or track that cannot be read
    /// in full is an error, distinct from there being no track.
    package static func samples(_ source: any MediaByteSource, entry: String, maxSamples: Int = .max) throws -> [Sample] {
        guard var found = try locate(source, entry: entry) else { return [] }
        return try wholeTrack(&found, entry: entry, maxSamples: maxSamples)
    }

    /// The samples of the located track, its box read once.
    private static func wholeTrack(
        _ found: inout Found, entry: String, maxSamples: Int, edgeCount: Int? = nil
    ) throws -> [Sample] {
        let trak = found.boxes.trak
        guard trak.size <= Int64(maxTrackLength) else { throw MP4ReadError.sampleTableTooLarge(size: trak.size) }
        guard let bytes = try found.walker.read(trak, maxBytes: maxTrackLength) else { throw MP4ReadError.truncatedMoov }
        return samples(bytes, entry: entry, maxSamples: maxSamples, edgeCount: edgeCount)
    }

    /// Read the table once and keep only the first and last packets.
    package static func edgeSamples(_ source: any MediaByteSource, entry: String, count: Int) throws -> [Sample] {
        guard count > 0, var found = try locate(source, entry: entry) else { return [] }
        return try wholeTrack(&found, entry: entry, maxSamples: .max, edgeCount: count)
    }

    /// The first `count` samples of the same track, read from the heads of its
    /// tables alone: the cost of a probe that wants one packet of a long
    /// recording, not of the whole table. Equal to `samples(...).prefix(count)`;
    /// a table whose head cannot be read this way falls back to the full read.
    package static func firstSamples(_ source: any MediaByteSource, entry: String, count: Int) throws -> [Sample] {
        guard count > 0, var found = try locate(source, entry: entry) else { return [] }
        let head = try headSamples(&found.walker, found.boxes, entry: entry, count: count)
        if !head.isEmpty { return Array(head.prefix(count)) }
        return Array(try wholeTrack(&found, entry: entry, maxSamples: .max).prefix(count))
    }

    // MARK: - Finding the track

    private struct Found {
        var walker: MP4BoxWalker
        var boxes: MP4TrackBoxes
    }

    /// The first trak whose sample description holds an entry of type `entry`.
    private static func locate(_ source: any MediaByteSource, entry: String) throws -> Found? {
        let top = try MP4Container.topLevelBoxes(source)
        guard let moov = top.first(where: { $0.type == "moov" }) else { return nil }
        let remaining = source.length - moov.offset
        let size = moov.size ?? remaining
        guard size >= Int64(moov.headerLength), size <= remaining else { throw MP4ReadError.truncatedMoov }
        var walker = MP4BoxWalker(source: source)
        let payload = (moov.offset + Int64(moov.headerLength))..<(moov.offset + size)
        for trak in try walker.children(in: payload) where trak.type == "trak" {
            let boxes = try walker.trackBoxes(trak)
            guard let stsd = boxes.stsd, let bytes = try walker.read(stsd, maxBytes: maxSampleDescriptionLength),
                  descriptionTypes(bytes).contains(entry) else { continue }
            return Found(walker: walker, boxes: boxes)
        }
        return nil
    }

    /// The types of the entries of a whole stsd box.
    private static func descriptionTypes(_ stsd: [UInt8]) -> [String] {
        guard let box = MP4Bytes.boxes(stsd, start: 0, end: stsd.count).first, box.payloadStart + 8 <= box.end else { return [] }
        return MP4Bytes.boxes(stsd, start: box.payloadStart + 8, end: box.end).map(\.type)
    }

    // MARK: - Heads of the tables

    /// The first samples of the track from the heads of its tables: whole
    /// chunks until `count` samples are in them, the first entries of stsz,
    /// stts and stsc, stco / co64, put back together as a small track for
    /// `samples(_:entry:)`. Empty when the tables do not allow it.
    private static func headSamples(_ walker: inout MP4BoxWalker, _ boxes: MP4TrackBoxes, entry: String, count: Int) throws -> [Sample] {
        guard let stbl = boxes.stbl else { return [] }
        let tables = try walker.children(in: stbl.payload, limit: 64)
        func table(_ type: String) -> MP4BoxRange? { tables.first { $0.type == type } }
        guard let mdhd = boxes.mdhd, let stsd = boxes.stsd, let stsz = table("stsz"),
              let stsc = table("stsc"), let stts = table("stts"),
              let offsets = table("stco") ?? table("co64"),
              let mdhdBytes = try walker.read(mdhd, maxBytes: 256),
              let stsdBytes = try walker.read(stsd, maxBytes: maxSampleDescriptionLength) else { return [] }
        let wide = offsets.type == "co64"
        let offsetWidth = wide ? 8 : 4

        // The runs of samples per chunk, and how many whole chunks hold `count` samples.
        let stscHead = try walker.prefix(of: stsc, count: stsc.at(8 + 12 * maxHeadEntries))
        guard stscHead.count >= stsc.at(8) else { return [] }
        let runCount = min(Int(MP4Bytes.u32(stscHead, stsc.at(4))), (stscHead.count - stsc.at(8)) / 12)
        guard runCount > 0 else { return [] }
        let runs: [(firstChunk: Int, perChunk: Int)] = (0..<runCount).map { index in
            let at = stsc.at(8) + 12 * index
            return (Int(MP4Bytes.u32(stscHead, at)), Int(MP4Bytes.u32(stscHead, at + 4)))
        }
        let offsetsHead = try walker.prefix(of: offsets, count: offsets.at(8))
        guard offsetsHead.count >= offsets.at(8) else { return [] }
        let chunkCount = Int(MP4Bytes.u32(offsetsHead, offsets.at(4)))
        var chunks = 0, wanted = 0, run = 0
        while wanted < count, chunks < chunkCount {
            chunks += 1
            while run + 1 < runs.count, runs[run + 1].firstChunk <= chunks { run += 1 }
            guard runs[run].perChunk > 0 else { return [] }
            wanted += runs[run].perChunk
        }
        guard chunks > 0 else { return [] }

        let sizeHead = try walker.prefix(of: stsz, count: stsz.at(12 + 4 * wanted))
        guard sizeHead.count >= stsz.at(12) else { return [] }
        let fixed = MP4Bytes.u32(sizeHead, stsz.at(4))
        let declared = Int(MP4Bytes.u32(sizeHead, stsz.at(8)))
        guard declared >= wanted, fixed > 0 || sizeHead.count >= stsz.at(12 + 4 * wanted) else { return [] }
        let sizes = fixed > 0 ? [] : Array(sizeHead[stsz.at(12)..<stsz.at(12 + 4 * wanted)])

        let timeHead = try walker.prefix(of: stts, count: stts.at(8 + 8 * maxHeadEntries))
        guard timeHead.count >= stts.at(8) else { return [] }
        let timeEntries = min(Int(MP4Bytes.u32(timeHead, stts.at(4))), (timeHead.count - stts.at(8)) / 8)
        var covered = 0, usedTimeEntries = 0
        while covered < wanted, usedTimeEntries < timeEntries {
            covered += Int(MP4Bytes.u32(timeHead, stts.at(8) + 8 * usedTimeEntries))
            usedTimeEntries += 1
        }
        guard covered >= wanted else { return [] }

        let positions = try walker.prefix(of: offsets, count: offsets.at(8 + offsetWidth * chunks))
        guard positions.count >= offsets.at(8 + offsetWidth * chunks) else { return [] }

        let versionFlags: [UInt8] = [0, 0, 0, 0]
        func truncated(_ type: String, _ head: [UInt8], _ box: MP4BoxRange, entries: Int, width: Int) -> [UInt8] {
            let start = box.headerLength + 8
            return MP4Bytes.box(type, versionFlags + MP4Bytes.bytes(UInt32(entries)) + Array(head[start..<(start + entries * width)]))
        }
        let sizeBox = MP4Bytes.box("stsz", versionFlags + MP4Bytes.bytes(fixed) + MP4Bytes.bytes(UInt32(wanted)) + sizes)
        let rebuilt = stsdBytes + sizeBox
            + truncated("stsc", stscHead, stsc, entries: runCount, width: 12)
            + truncated("stts", timeHead, stts, entries: usedTimeEntries, width: 8)
            + truncated(offsets.type, positions, offsets, entries: chunks, width: offsetWidth)
        let track = MP4Bytes.box("trak", MP4Bytes.box("mdia", mdhdBytes + MP4Bytes.box("minf", MP4Bytes.box("stbl", rebuilt))))
        return Self.samples(track, entry: entry)
    }

    /// The samples of the first track whose sample description has an entry
    /// of type `entry`, in time order: every one when `maxSamples` allows,
    /// else every n-th spread over the recording, its last one included.
    /// Empty when there is no such track or its tables do not add up.
    package static func samples(_ b: [UInt8], entry: String, maxSamples: Int = .max, edgeCount: Int? = nil) -> [Sample] {
        for track in MP4Bytes.boxes(b, start: 0, end: b.count) where track.type == "trak" {
            guard let mdia = child("mdia", track, b), let mdhd = child("mdhd", mdia, b),
                  let minf = child("minf", mdia, b), let stbl = child("stbl", minf, b),
                  let stsd = child("stsd", stbl, b), stsd.payloadStart + 8 <= stsd.end else { continue }
            let descriptions = MP4Bytes.boxes(b, start: stsd.payloadStart + 8, end: stsd.end)
            guard let description = descriptions.firstIndex(where: { $0.type == entry }) else { continue }
            guard mdhd.payloadStart < mdhd.end, b[mdhd.payloadStart] <= 1 else { return [] }
            let scaleOffset = mdhd.payloadStart + (b[mdhd.payloadStart] == 1 ? 20 : 12)
            guard scaleOffset + 4 <= mdhd.end else { return [] }
            let scale = Double(MP4Bytes.u32(b, scaleOffset))
            guard scale > 0,
                  let stsz = child("stsz", stbl, b), stsz.payloadStart + 12 <= stsz.end,
                  let stsc = child("stsc", stbl, b), let stts = child("stts", stbl, b),
                  let offsets = child("stco", stbl, b) ?? child("co64", stbl, b) else { return [] }
            let chunks = table(stsc, stride: 12, bytes: b)
            let times = table(stts, stride: 8, bytes: b)
            let positions = table(offsets, stride: offsets.type == "co64" ? 8 : 4, bytes: b)
            let count = Int(MP4Bytes.u32(b, stsz.payloadStart + 8))
            let fixed = Int(MP4Bytes.u32(b, stsz.payloadStart + 4))
            guard count > 0, count <= 10_000_000, !chunks.isEmpty, !times.isEmpty,
                  MP4Bytes.u32(b, chunks[0]) == 1,
                  fixed > 0 || count <= (stsz.end - stsz.payloadStart - 12) / 4 else { return [] }
            // ⌈count / maxSamples⌉, without overflowing for "every sample" (.max).
            let step = (count - 1) / max(1, maxSamples) + 1
            var result: [Sample] = []
            var index = 0, chunkRun = 0, timeRun = 0
            var timeRemaining = Int(MP4Bytes.u32(b, times[0]))
            var ticks = 0.0
            for (chunkIndex, position) in positions.enumerated() {
                while chunkRun + 1 < chunks.count, Int(MP4Bytes.u32(b, chunks[chunkRun + 1])) <= chunkIndex + 1 { chunkRun += 1 }
                let run = chunks[chunkRun]
                let perChunk = Int(MP4Bytes.u32(b, run + 4))
                let matchingDescription = Int(MP4Bytes.u32(b, run + 8)) == description + 1
                var offset = offsets.type == "co64" ? MP4Bytes.u64(b, position) : UInt64(MP4Bytes.u32(b, position))
                guard perChunk > 0, perChunk <= count - index else { return [] }
                for _ in 0..<perChunk {
                    while timeRemaining == 0, timeRun + 1 < times.count {
                        timeRun += 1
                        timeRemaining = Int(MP4Bytes.u32(b, times[timeRun]))
                    }
                    guard timeRemaining > 0 else { return [] }
                    let duration = Double(MP4Bytes.u32(b, times[timeRun] + 4))
                    let size = fixed > 0 ? fixed : Int(MP4Bytes.u32(b, stsz.payloadStart + 12 + 4 * index))
                    let wanted = edgeCount.map { index < $0 || index >= count - $0 }
                        ?? (index % step == 0 || index == count - 1)
                    if matchingDescription, wanted {
                        result.append(Sample(offset: offset, size: size, time: ticks / scale, duration: duration / scale))
                    }
                    guard offset <= UInt64.max - UInt64(size) else { return [] }
                    offset += UInt64(size)
                    ticks += duration
                    timeRemaining -= 1
                    index += 1
                }
                if index == count { return result }
            }
            return []
        }
        return []
    }

    /// Whether `sample` lies within a file of `length` bytes and is at most `maximumSize` long.
    package static func fits(_ sample: Sample, length: Int64, maximumSize: Int) -> Bool {
        sample.size > 0 && sample.size <= maximumSize
            && sample.offset <= UInt64(max(0, length))
            && UInt64(sample.size) <= UInt64(max(0, length)) - sample.offset
    }

    private static func child(_ type: String, _ parent: MP4Bytes.Box, _ bytes: [UInt8]) -> MP4Bytes.Box? {
        MP4Bytes.boxes(bytes, start: parent.payloadStart, end: parent.end).first { $0.type == type }
    }

    private static func table(_ box: MP4Bytes.Box, stride: Int, bytes: [UInt8]) -> [Int] {
        let start = box.payloadStart
        guard start + 8 <= box.end else { return [] }
        let count = Int(MP4Bytes.u32(bytes, start + 4))
        guard count <= (box.end - start - 8) / stride else { return [] }
        return (0..<count).map { start + 8 + $0 * stride }
    }
}

private nonisolated extension MP4BoxRange {
    /// The index of payload byte `n` in the bytes of the whole box.
    func at(_ n: Int) -> Int { headerLength + n }
}
