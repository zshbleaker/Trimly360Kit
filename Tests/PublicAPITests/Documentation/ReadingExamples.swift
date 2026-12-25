//
//  ReadingExamples.swift
//  PublicAPITests
//
//  The code of the README and the documentation that reads files, word for word
//  (`DocumentationTests` compares them), and what it gives.
//

import AVFoundation
import Foundation
import simd
import Testing
import Trimly360Kit

// MARK: - The examples

/// A thumbnail of the front of a 360° video; nil for any other file.
func frontThumbnail(of url: URL) async throws -> CGImage? {
    let video = try await SphericalVideo.open(url, keepingAsset: true)
    guard let layout = video.inspection.layout, let asset = video.asset else { return nil }
    return try await SphericalStillComposition.frontThumbnail(
        from: asset, layout: layout, maximumSize: CGSize(width: 512, height: 288)
    )
}

/// A container that a server hands out in ranges. `fetch` is yours: it blocks
/// until it has the bytes, and throws when it cannot get them.
struct RemoteSource: SphericalByteSource {
    let length: Int64
    let fetch: @Sendable (Range<Int64>) throws -> Data

    func read(at offset: Int64, count: Int) throws -> Data {
        guard offset >= 0, offset < length, count > 0 else { return Data() }
        return try fetch(offset..<min(length, offset + Int64(count)))
    }
}

/// What a caller keeps of a probe.
struct StoredProbe: Codable {
    let request: SphericalProbeRequest
    let layout: SphericalLayout?
}

/// The stored layout while the tracks and declarations are still the same, else
/// a new one.
func layout(
    for request: SphericalProbeRequest, stored: inout StoredProbe?, reading source: any SphericalByteSource
) throws -> SphericalLayout? {
    if let stored, stored.request == request { return stored.layout }
    let inspection = try request.inspect(reading: source)
    stored = StoredProbe(request: request, layout: inspection.layout)
    return inspection.layout
}

/// The source pixels in the middle of the picture when looking to `view`.
func source(
    of view: SphericalView, layout: SphericalLayout, tracks: [SphericalProbe.VideoTrack]
) -> [SphericalSampler.Sample] {
    SphericalSampler(layout: layout, tracks: tracks)?.samples(for: view.direction) ?? []
}

/// Where the camera pointed at `seconds`, and a picture that is held still.
func steady(
    _ liveView: LiveSphericalView, layout: SphericalLayout, motion: SphericalMotionData?, at seconds: Double
) -> simd_quatd? {
    let settings = SphericalStabilization(stabilize: true, horizonLock: true)
    liveView.motion = SphericalMotionCorrection.resolve(settings, layout: layout, data: motion)
    return motion?.track?.attitudeIfCovered(at: seconds)
}

/// A copy of a finished equirectangular MP4 with Spherical Video V2 tags. The
/// movie box has to follow all media data.
func writeTaggedCopy(of url: URL, to destination: URL) throws {
    let source = try LocalSphericalByteSource(url: url)
    let boxes = try SphericalVideoMetadataReader.topLevelBoxes(source)
    let movie = try SphericalVideoMetadataWriter.rewritableMoov(in: boxes, fileLength: source.length)
    guard let size = movie.size else { throw SphericalMetadataWriteError.malformed }
    let old = try source.read(at: movie.offset, count: Int(size))
    let tagged = try SphericalVideoMetadataWriter.injecting(
        intoMoovBox: old, bounds: .full, stereo: .mono, tool: "Example"
    )
    let end = movie.offset + size
    let tail = try source.read(at: end, count: Int(source.length - end))

    // The writing is yours. Writing into a copy, a failure loses nothing.
    try FileManager.default.copyItem(at: url, to: destination)
    let handle = try FileHandle(forWritingTo: destination)
    defer { try? handle.close() }
    try handle.seek(toOffset: UInt64(movie.offset))
    try handle.write(contentsOf: tagged + tail)
}

/// The library's errors are in English, for logs: the words an app shows are its own.
func explain(_ error: any Error) -> String {
    switch error {
    case is CancellationError: "cancelled"
    case let error as SphericalInputError: "wrong input: \(error)"
    case let error as SphericalMotionReadError: error.description
    case let error as SphericalCompositionError: error.description
    case let error as SphericalCompositorError: error.description
    case let error as SphericalMetadataWriteError: "cannot be tagged: \(error)"
    default: error.localizedDescription
    }
}

// MARK: - What they give

struct ReadingExampleTests {
    private static let sphere = SyntheticMP4.file(metadata: SphericalVideoMetadataWriter.sv3dBox(bounds: .full, tool: ""))

    private func temporaryURL(_ name: String) -> URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("trimly360-\(UUID().uuidString)-\(name)")
    }

    @Test func noThumbnailOfAFlatFile() async throws {
        let url = temporaryURL("flat.mp4")
        try SyntheticMP4.file().write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }
        #expect(try await frontThumbnail(of: url) == nil)
    }

    @Test(.enabled(if: canStitch, "This machine has no GPU that runs the stitch kernels."))
    func aThumbnailOfAFinishedVideo() async throws {
        let shown = try await PaintedVideo.sphere.withAsset { painted in
            let tagged = temporaryURL("sphere.mov")
            defer { try? FileManager.default.removeItem(at: tagged) }
            try writeTaggedCopy(of: painted.url, to: tagged)
            let thumbnail = try #require(try await frontThumbnail(of: tagged))
            #expect(thumbnail.width == 512 && thumbnail.height == 288)
            return try middle(of: thumbnail)
        }
        let painted = try PaintedVideo.sphere.colour(at: .front, layout: .equirectangular(.full)) - shown
        #expect(max(abs(painted.x), abs(painted.y), abs(painted.z)) < 8, "\(painted)")
    }

    @Test func aRemoteSourceGivesTheSameAnswer() throws {
        let data = Self.sphere
        let source = RemoteSource(length: Int64(data.count)) { range in
            data.subdata(in: Int(range.lowerBound)..<Int(range.upperBound))
        }
        let request = SphericalProbeRequest(videoTracks: [.init(id: 1, width: 3840, height: 1920)])
        #expect(try request.inspect(reading: source).layout == .equirectangular(.full))
        #expect(try source.read(at: source.length, count: 8).isEmpty)
    }

    @Test func aStoredProbeIsUsedAgain() throws {
        let request = SphericalProbeRequest(videoTracks: [.init(id: 1, width: 3840, height: 1920)])
        var stored: StoredProbe?
        #expect(try layout(for: request, stored: &stored, reading: SphericalDataSource(Self.sphere)) == .equirectangular(.full))
        // Nothing is read: an empty source would give no layout.
        #expect(try layout(for: request, stored: &stored, reading: SphericalDataSource(Data())) == .equirectangular(.full))
        let decoded = try JSONDecoder().decode(StoredProbe.self, from: JSONEncoder().encode(stored))
        #expect(decoded.request == request && decoded.layout == .equirectangular(.full))
    }

    @Test func theDirectionIsTheViewFrames() throws {
        let tracks = [SphericalProbe.VideoTrack(id: 1, width: 3840, height: 1920)]
        let full = SphericalLayout.equirectangular(.full)
        let ahead = try #require(source(of: .front, layout: full, tracks: tracks).first)
        #expect(abs(ahead.x - 1920) < 1e-9 && abs(ahead.y - 960) < 1e-9)
        let right = try #require(source(of: .right, layout: full, tracks: tracks).first)
        #expect(abs(right.x - 2880) < 1e-9 && abs(right.y - 960) < 1e-9)
        let above = try #require(source(of: .init(pitchDegrees: 45), layout: full, tracks: tracks).first)
        #expect(abs(above.y - 480) < 1e-9)
    }

    @Test func nothingIsSteadiedWithoutTelemetry() {
        let live = LiveSphericalView()
        #expect(steady(live, layout: .equirectangular(.full), motion: nil, at: 0) == nil)
        #expect(live.motion == nil)
    }

    @Test func aCopyIsTagged() throws {
        let original = temporaryURL("plain.mp4"), copy = temporaryURL("tagged.mp4")
        try SyntheticMP4.file().write(to: original)
        defer {
            try? FileManager.default.removeItem(at: original)
            try? FileManager.default.removeItem(at: copy)
        }
        try writeTaggedCopy(of: original, to: copy)
        let metadata = try SphericalVideoMetadataReader.read(LocalSphericalByteSource(url: copy))
        #expect(metadata?.projection == .equirectangular(.full) && metadata?.stereo == .mono)
        #expect(try Data(contentsOf: original) == SyntheticMP4.file())
        #expect(throws: SphericalMetadataWriteError.alreadyTagged) { try writeTaggedCopy(of: copy, to: temporaryURL("again.mp4")) }
    }

    @Test func errorsInWords() {
        #expect(explain(CancellationError()) == "cancelled")
        #expect(explain(SphericalInputError.nonFileURL) == "wrong input: nonFileURL")
        #expect(explain(SphericalMotionReadError.truncatedMoov).contains("moov"))
    }
}
