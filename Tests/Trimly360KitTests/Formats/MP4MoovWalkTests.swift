//
//  MP4MoovWalkTests.swift
//  Trimly360KitTests
//
//  The probe and the motion readers do not depend on the size of the moov
//  box: they walk its child boxes a header at a time and read only the one track
//  they need. Synthetic files whose moov is past 4 MiB, with the box they want in
//  a later track.
//

import TrimlyMediaKitTestSupport
@_spi(Trimly360Kit) import TrimlyMediaKit
import Foundation
import Testing
@testable import Trimly360Kit

@Suite("Reading tracks of a large moov")
struct MP4MoovWalkTests {
    private static let mebibyte = 1024 * 1024

    // MARK: - Fixtures

    /// A video track whose sample entry has the 78-byte visual header, then
    /// `children` (st3d, sv3d), then `bulk` bytes of padding after the stsd.
    private static func video(children: [[UInt8]], bulk: Int, trackID: Int = 1) -> [UInt8] {
        let entry = MP4Fixture.box("hvc1", MP4Fixture.visualSampleEntryFields(width: 4096, height: 2048)
            + MP4Fixture.box("hvcC", MP4Fixture.zeros(30)) + children.flatMap { $0 })
        let description = MP4Fixture.fullBox("stsd", MP4Fixture.uint32(1) + entry)
        return MP4Fixture.box("trak", MP4Fixture.tkhd(trackID: trackID)
            + MP4Fixture.box("mdia", MP4Fixture.mdhd(timescale: 1000, duration: 0)
                + MP4Fixture.hdlr("vide")
                + MP4Fixture.box("minf", MP4Fixture.box("stbl", description + MP4Fixture.box("free", MP4Fixture.zeros(bulk))))))
    }

    /// An MP4 whose moov holds `leading` tracks, then one metadata track of
    /// sample entry `entry` and the samples `payloads`, `perChunk` to a chunk,
    /// `ticks` long at 1000 ticks a second; the moov follows the media data.
    private static func metadataFile(
        entry: String, payloads: [[UInt8]], ticks: Int = 20, perChunk: Int = 1, leading: [[UInt8]] = []
    ) -> Data {
        let start = MP4Fixture.ftyp.count + 8
        var offsets: [Int] = []
        var position = start
        for (index, payload) in payloads.enumerated() {
            if index % perChunk == 0 { offsets.append(position) }
            position += payload.count
        }
        let tables = MP4Fixture.fullBox("stsd", MP4Fixture.uint32(1) + MP4Fixture.box(entry, MP4Fixture.zeros(8)))
            + MP4Fixture.fullBox("stts", MP4Fixture.uint32(1) + MP4Fixture.uint32(payloads.count) + MP4Fixture.uint32(ticks))
            + MP4Fixture.fullBox("stsc", MP4Fixture.uint32(1) + MP4Fixture.uint32(1) + MP4Fixture.uint32(perChunk) + MP4Fixture.uint32(1))
            + MP4Fixture.fullBox("stsz", MP4Fixture.uint32(0) + MP4Fixture.uint32(payloads.count)
                + payloads.flatMap { MP4Fixture.uint32($0.count) })
            + MP4Fixture.fullBox("stco", MP4Fixture.uint32(offsets.count) + offsets.flatMap { MP4Fixture.uint32($0) })
        let track = MP4Fixture.box("trak", MP4Fixture.box("mdia",
            MP4Fixture.mdhd(timescale: 1000, duration: ticks * payloads.count)
                + MP4Fixture.box("minf", MP4Fixture.box("stbl", tables))))
        return MP4Fixture.file(MP4Fixture.moov(leading + [track]), moovAtEnd: true, mdat: MP4Fixture.box("mdat", payloads.flatMap { $0 }))
    }

    private static func payloads(_ count: Int) -> [[UInt8]] {
        (0..<count).map { index in [UInt8](repeating: UInt8(truncatingIfNeeded: index), count: 40 + index % 7) }
    }

    // MARK: - sv3d

    @Test("an sv3d in a later track of a moov past 4 MiB is found: the tracks before it are skipped, not read")
    func sv3dInLaterTrack() throws {
        let data = MP4Fixture.file(MP4Fixture.moov([
            MP4Fixture.paddedMetadataTrack("gpmd", bulk: 5 * Self.mebibyte, trackID: 1),
            Self.video(children: [MP4Fixture.sv3dEquirectangular()], bulk: 0, trackID: 2),
        ]), moovAtEnd: true)
        let source = RecordingByteSource(data)
        let metadata = try #require(try SphericalVideoMetadataReader.read(source))
        #expect(metadata.equirectangularBounds == .full)
        #expect(source.bytesRead < 256 * 1024, "read \(source.bytesRead) bytes")
        let layout = try SphericalProbeRequest(pathExtension: "mp4", videoTracks: [.init(id: 2, width: 4096, height: 2048)])
            .inspect(reading: RecordingByteSource(data)).layout
        #expect(layout == .equirectangular(.full))
    }

    @Test("a video track past 4 MiB on its own keeps its sv3d: only its sample description is read")
    func sv3dInHugeVideoTrack() throws {
        let data = MP4Fixture.file(MP4Fixture.moov([
            Self.video(children: [MP4Fixture.st3d(stereoMode: 0), MP4Fixture.sv3dEquirectangular()], bulk: 6 * Self.mebibyte),
        ]), moovAtEnd: true)
        let source = RecordingByteSource(data)
        let metadata = try #require(try SphericalVideoMetadataReader.read(source))
        #expect(metadata.equirectangularBounds == .full)
        #expect(metadata.stereo == .mono)
        #expect(source.bytesRead < 256 * 1024, "read \(source.bytesRead) bytes")
    }

    @Test("a moov at the head of the file past 4 MiB is walked the same way")
    func sv3dMoovAtHead() throws {
        let data = MP4Fixture.file(MP4Fixture.moov([
            Self.video(children: [MP4Fixture.sv3dEquirectangular()], bulk: 5 * Self.mebibyte),
        ]))
        #expect(try SphericalVideoMetadataReader.read(RecordingByteSource(data))?.equirectangularBounds == .full)
    }

    @Test("a huge unrelated track after a flat video track does not turn it into anything")
    func flatStaysFlat() throws {
        let data = MP4Fixture.file(MP4Fixture.moov([
            Self.video(children: [], bulk: 0),
            MP4Fixture.paddedMetadataTrack("gpmd", bulk: 5 * Self.mebibyte, trackID: 2),
        ]), moovAtEnd: true)
        #expect(try SphericalVideoMetadataReader.read(RecordingByteSource(data)) == nil)
    }

    @Test("a moov whose declared size is past the end of the file reads what is there without a crash")
    func damagedMoov() throws {
        var data = [UInt8](MP4Fixture.file(MP4Fixture.moov([Self.video(children: [MP4Fixture.sv3dEquirectangular()], bulk: 0)]), moovAtEnd: true))
        data.removeLast(40)
        _ = try SphericalVideoMetadataReader.read(RecordingByteSource(Data(data)))
        for count in stride(from: 0, to: data.count, by: 97) {
            _ = try SphericalVideoMetadataReader.read(RecordingByteSource(Data(data.prefix(count))))
        }
    }

    // MARK: - Sample tables

    @Test("the sample table of a track is read from a moov past 4 MiB, the video track's tables left alone")
    func sampleTableOfLaterTrack() throws {
        let payloads = Self.payloads(300)
        let data = Self.metadataFile(
            entry: "djmd", payloads: payloads, leading: [Self.video(children: [], bulk: 5 * Self.mebibyte)]
        )
        let source = RecordingByteSource(data)
        let samples = try MP4SampleTable.samples(source, entry: "djmd")
        #expect(samples.count == 300)
        #expect(samples[0].size == payloads[0].count)
        #expect(Approx.equal(samples[299].time, 299 * 0.02, tolerance: 1e-9))
        #expect(source.bytesRead < 128 * 1024, "read \(source.bytesRead) bytes")
        #expect(try MP4SampleTable.samples(source, entry: "gpmd").isEmpty)
    }

    @Test("a file with no moov, or no such track, has no samples")
    func noSamples() throws {
        #expect(try MP4SampleTable.samples(MediaDataSource(Data(MP4Fixture.zeros(512))), entry: "djmd").isEmpty)
        #expect(try MP4SampleTable.samples(MediaDataSource(Self.metadataFile(entry: "gpmd", payloads: Self.payloads(3))), entry: "djmd").isEmpty)
    }

    @Test("the track itself has a justified cap: one past it is reported as such, not as missing motion")
    func trackTooLarge() throws {
        let giant = MP4Fixture.paddedMetadataTrack("gpmd", bulk: MP4SampleTable.maxTrackLength, trackID: 1)
        let data = MP4Fixture.file(MP4Fixture.moov([giant]), moovAtEnd: true)
        #expect(throws: MP4ReadError.self) {
            try MP4SampleTable.samples(MediaDataSource(data), entry: "gpmd")
        }
        do {
            _ = try MP4SampleTable.samples(MediaDataSource(data), entry: "gpmd")
        } catch let MP4ReadError.sampleTableTooLarge(size) {
            #expect(size > Int64(MP4SampleTable.maxTrackLength))
        } catch {
            Issue.record("unexpected \(error)")
        }
    }

    @Test("a moov that ends before its declared size is a truncated read")
    func truncatedMoov() {
        let data = MP4Fixture.file(MP4Fixture.moov([Self.video(children: [], bulk: 0)]), moovAtEnd: true)
        #expect(throws: MP4ReadError.truncatedMoov) {
            try MP4SampleTable.samples(MediaDataSource(Data(data.dropLast(10))), entry: "djmd")
        }
    }

    @Test("the first samples are the head of the table, read from the heads of its boxes")
    func firstSamples() throws {
        for perChunk in [1, 4] {
            let payloads = Self.payloads(20000)
            let data = Self.metadataFile(
                entry: "djmd", payloads: payloads, perChunk: perChunk, leading: [Self.video(children: [], bulk: 64 * 1024)]
            )
            let full = try MP4SampleTable.samples(MediaDataSource(data), entry: "djmd")
            let source = RecordingByteSource(data)
            let head = try MP4SampleTable.firstSamples(source, entry: "djmd", count: 5)
            #expect(head == Array(full.prefix(5)), "perChunk \(perChunk)")
            // Headers and the first entries of the tables, no more: the full
            // tables of 20000 samples are 160 KB and more. (The top-level walk's
            // first 64 KiB request is the probe's own, counted out.)
            #expect(source.bytesRead - 64 * 1024 < 32 * 1024, "read \(source.bytesRead) bytes, perChunk \(perChunk)")
        }
    }

    @Test("fewer samples than asked for are all of them; none is none")
    func firstSamplesShortTable() throws {
        let data = Self.metadataFile(entry: "djmd", payloads: Self.payloads(3))
        #expect(try MP4SampleTable.firstSamples(MediaDataSource(data), entry: "djmd", count: 5).count == 3)
        #expect(try MP4SampleTable.firstSamples(MediaDataSource(data), entry: "gpmd", count: 5).isEmpty)
        #expect(try MP4SampleTable.firstSamples(MediaDataSource(Data(MP4Fixture.zeros(64))), entry: "djmd", count: 5).isEmpty)
    }
}
