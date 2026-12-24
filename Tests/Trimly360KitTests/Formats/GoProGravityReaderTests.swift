import Foundation
import Testing
@testable import Trimly360Kit

@Suite("GoPro gravity reader")
struct GoProGravityReaderTests {
    /// The whole gravity timeline, as the telemetry read gives it.
    private static func timeline(_ source: any SphericalByteSource) throws -> GoProGravityTimeline? {
        try GoProMotionReader.read(source)?.gravity
    }

    @Test("gpmd offsets, chunk sizes and stts locate gravity on the source clock",
          arguments: [false, true], [1, 2])
    func sampleTables(wideOffsets: Bool, samplesPerChunk: Int) throws {
        for fixedSize in [false, true] {
            let bytes = GoProStub.fileWithGravity(wideOffsets: wideOffsets, fixedSize: fixedSize, samplesPerChunk: samplesPerChunk)
            let gravity = try #require(try Self.timeline(SphericalDataSource(bytes)))
            #expect(gravity.samples.map(\.time) == [0, 0.5, 1, 1.5])
            #expect(Approx.equal(gravity.samples[0].down, Vec3(0, -0.6, 0.8), tolerance: 1e-9))
            #expect(Approx.equal(gravity.samples[3].down, Vec3(0.6, -0.8, 0), tolerance: 1e-9))
            let start = RecordingByteSource(bytes)
            #expect(try GoProGravityReader.startDown(start) == gravity.samples[0].down)
            #expect(start.bytesRead < 128 * 1024)
        }
    }

    @Test("image orientation rotates body gravity into the encoded picture's frame")
    func imageOrientation() throws {
        // A 90° rotation around raw GRAV.z turns (0, .6, .8) into (-.6, 0, .8).
        // IORI follows GRAV in the packet: stopping at the first stream loses it.
        let bytes = GoProStub.fileWithGravity(imageOrientation: [7071, 0, 0, 7071])
        let timeline = try #require(try Self.timeline(SphericalDataSource(bytes)))
        #expect(Approx.equal(try #require(timeline.down(at: 0)), Vec3(-0.6, 0, 0.8), tolerance: 1e-9))
        let start = try #require(try GoProGravityReader.startDown(SphericalDataSource(bytes)))
        #expect(Approx.equal(start, Vec3(-0.6, 0, 0.8), tolerance: 1e-9))
    }

    @Test("the telemetry read covers a long recording to its last packet, every packet once, in one batch")
    func longRecording() throws {
        let source = BatchRecordingSource(GoProStub.fileWithGravity(packetCount: 300))
        let gravity = try #require(try Self.timeline(source))
        #expect(gravity.samples.first?.time == 0)
        #expect(gravity.samples.last?.time == 299.5)
        #expect(gravity.samples.count == 600)
        #expect(source.batches == [256, 44], "one pass over the packets, in batches")
    }

    @Test("the probe's start levelling reads the first telemetry packet only and levels the first frame as the timeline does")
    func startOnly() throws {
        let bytes = GoProStub.fileWithGravity(packetCount: 300)
        let timeline = try #require(try Self.timeline(SphericalDataSource(bytes)))
        let start = RecordingByteSource(bytes)
        let down = try #require(try GoProGravityReader.startDown(start))
        let short = RecordingByteSource(GoProStub.fileWithGravity(packetCount: 2))
        _ = try GoProGravityReader.startDown(short)
        // Headers are found a window at a time, so a longer table may cost a read or two more; never one per packet.
        #expect(start.reads.count <= short.reads.count + 4 && start.reads.count < 20, "one packet, however long the recording")
        #expect(GoProGravityTimeline.levelledFrame(down: down) == timeline.viewToCamera(at: 0), "the first frame levels exactly as the telemetry does")
    }

    @Test("a layout keeps the start levelling only, and levels by it")
    func startOnlyProbe() throws {
        let tracks = [SphericalProbe.VideoTrack(id: 1, width: 4096, height: 1344), SphericalProbe.VideoTrack(id: 6, width: 4096, height: 1344)]
        let bytes = GoProStub.fileWithGravity(packetCount: 300)
        let request = SphericalProbeRequest(pathExtension: "360", videoTracks: tracks)
        let layout = try #require(try request.inspect(reading: SphericalDataSource(bytes)).layout)
        guard case let .goProEAC(geometry, _) = layout else {
            Issue.record("not a GoPro layout")
            return
        }
        let timeline = try #require(try Self.timeline(SphericalDataSource(bytes)))
        #expect(geometry.startDown == timeline.samples.first?.down)
        #expect(geometry.viewToCamera == timeline.viewToCamera(at: 0))
    }

    @Test("bad telemetry, zero vectors, missing gpmd and truncated containers fall back safely")
    func malformed() throws {
        let bytes = [UInt8](GoProStub.fileWithGravity())
        for count in stride(from: 0, to: bytes.count, by: 13) {
            let source = SphericalDataSource(Data(bytes.prefix(count)))
            #expect(try GoProGravityReader.startDown(source) == nil)
            do {
                let timeline = try Self.timeline(source)
                #expect(timeline == nil)
            } catch SphericalMotionReadError.truncatedMoov {
                // The full read can report an incomplete sample table.
            }
        }
        #expect(try GoProGravityReader.startDown(SphericalDataSource(GoProStub.file())) == nil)
        #expect(try GoProMotionReader.read(SphericalDataSource(GoProStub.file())) == nil)
        for body in [[UInt8](), Array("GRAV".utf8) + [115, 6, 255, 255], Array("GRAV".utf8) + [115, 6, 0, 1] + [UInt8](repeating: 0, count: 8)] {
            let decoded = GoProGravityReader.vectors(body, range: 0..<body.count, depth: 0)
            #expect(decoded.allSatisfy { $0 == nil })
        }
    }

    @Test("the track layout is still usable if the moov is too large for start levelling")
    func oversizedMoovDoesNotHideLayout() throws {
        let tracks = [
            SphericalProbe.VideoTrack(id: 1, width: 4096, height: 1344),
            SphericalProbe.VideoTrack(id: 6, width: 4096, height: 1344),
        ]
        let moov = MP4Fixture.moov([MP4Fixture.paddedMetadataTrack("gpmd", bulk: MP4SampleTable.maxTrackLength, trackID: 1)])
        let layout = try SphericalProbeRequest(pathExtension: "360", videoTracks: tracks)
            .inspect(reading: SphericalDataSource(Data(moov))).layout
        #expect(layout != nil)
        #expect(layout == SphericalProbe.goProLayout(videoTracks: tracks))
    }

    @Test("float GRAV keeps invalid samples in their time slots and does not use gyro axis order")
    func floatGravity() {
        let payload = [Float(0.2), 0.6, 0.7745967, .nan, 0, 0, -0.2, 0.6, 0.7745967]
            .flatMap { MP4Fixture.uint32(Int($0.bitPattern)) }
        let bytes = Array("GRAV".utf8) + [102, 12, 0, 3] + payload
        let decoded = GoProGravityReader.vectors(bytes, range: 0..<bytes.count, depth: 0)
        #expect(decoded.count == 3)
        #expect(decoded[1] == nil)
        #expect(decoded[0].map { abs($0.x - 0.2) < 1e-6 && abs($0.y + 0.6) < 1e-6 } == true)
        #expect(decoded[2].map { abs($0.x + 0.2) < 1e-6 && abs($0.y + 0.6) < 1e-6 } == true)
    }
}
