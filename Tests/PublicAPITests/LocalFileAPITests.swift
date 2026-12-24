//
//  LocalFileAPITests.swift
//  PublicAPITests
//
//  The first examples of the documentation, as a caller would paste them: a
//  local file by its URL, and the same steps done with an asset or a byte
//  source of the caller's own.
//

import AVFoundation
import Foundation
import Testing
import Trimly360Kit

// MARK: - The examples

func describe(_ url: URL) async throws -> String {
    let report = try await SphericalVideo.open(url).inspection
    switch report.outcome {
    case .supported(let layout):
        return layout.cameraName ?? "Spherical video"
    case .unsupported(let reason):
        return String(describing: reason)
    case .noEvidence:
        return "No spherical projection detected"
    case .notProbed(let reason):
        return String(describing: reason)
    }
}

func printMotion(_ url: URL) async throws {
    let video = try await SphericalVideo.open(url)
    if let motion = try await video.loadMotion() {
        if let track = motion.track {
            print(track.startTime, track.endTime, track.isTruncated)
        }
        if let gravity = motion.gravity {
            print(gravity.samples.count, gravity.isTruncated)
        }
    }
}

func inspectOriginal(_ bytes: any SphericalByteSource) throws -> SphericalInspection {
    let request = SphericalProbeRequest(
        pathExtension: "insv",
        videoTracks: [
            .init(id: 1, width: 3840, height: 3840),
            .init(id: 6, width: 3840, height: 3840)
        ]
    )
    return try request.inspect(reading: bytes)
}

func inspectAndReadMotion(
    _ bytes: any SphericalByteSource, knownExtension: String, tracks: [SphericalProbe.VideoTrack]
) throws -> SphericalInspection {
    let request = SphericalProbeRequest(pathExtension: knownExtension, videoTracks: tracks)
    let inspection = try request.inspect(reading: bytes)
    if let layout = inspection.layout, SphericalMotionReader.mayHaveMotion(layout) {
        let motion = try SphericalMotionReader.read(bytes, layout: layout)
        print(motion?.hasAttitude == true)
    }
    return inspection
}

func metadataOnly(_ data: Data) throws -> SphericalVideoMetadata? {
    let metadata = try SphericalVideoMetadataReader.read(SphericalDataSource(data))
    return metadata
}

// MARK: - What they give

struct LocalFileAPITests {
    private static let sphere = SyntheticMP4.file(metadata: SphericalVideoMetadataWriter.sv3dBox(bounds: .full, tool: ""))
    private static let faces = SyntheticMP4.file(tracks: [
        SyntheticMP4.track(id: 1, width: 4096, height: 1344), SyntheticMP4.track(id: 6, width: 4096, height: 1344),
    ])

    /// Runs `body` on a file with `data`, and removes the file.
    private func withFile<Value>(_ data: Data, named name: String, _ body: (URL) async throws -> Value) async throws -> Value {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("trimly360-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let url = folder.appendingPathComponent(name)
        try data.write(to: url)
        return try await body(url)
    }

    @Test func aFileInWords() async throws {
        #expect(try await withFile(Self.sphere, named: "sphere.mp4", describe) == "Spherical video")
        #expect(try await withFile(Self.faces, named: "GS010001.360", describe) == "GoPro MAX")
        #expect(try await withFile(Self.sphere, named: "sphere.osv", describe) == "rawTrackLayout")
        #expect(try await withFile(SyntheticMP4.file(), named: "flat.MOV", describe) == "No spherical projection detected")
        #expect(try await withFile(SyntheticMP4.file(tracks: []), named: "empty.mp4", describe) == "noVideoTrack")
        #expect(try await withFile(Self.sphere, named: "sphere", describe) == "unsupportedExtension")
    }

    @Test func telemetryThatIsNotThere() async throws {
        try await withFile(Self.faces, named: "GS010001.360") { url in
            try await printMotion(url)
            #expect(try await SphericalVideo.open(url).loadMotion() == nil)
        }
        let ofASphere = try await withFile(Self.sphere, named: "sphere.mp4") { try await SphericalVideo.open($0).loadMotion() }
        #expect(ofASphere == nil)
    }

    @Test func whatIsAnError() async throws {
        let remote = try #require(URL(string: "https://example.com/clip.mp4"))
        await #expect(throws: SphericalInputError.nonFileURL) { try await SphericalVideo.open(remote) }
        let missing = FileManager.default.temporaryDirectory.appendingPathComponent("trimly360-\(UUID().uuidString).insv")
        await #expect(throws: (any Error).self) { try await SphericalVideo.open(missing) }
        let cancelled = Task {
            while !Task.isCancelled { await Task.yield() }
            _ = try await SphericalVideo.open(missing)
        }
        cancelled.cancel()
        await #expect(throws: CancellationError.self) { try await cancelled.value }
    }

    /// A value to hand from task to task, and to use from the main actor.
    @MainActor
    @Test func aVideoCrossesTasks() async throws {
        try await withFile(Self.faces, named: "GS010001.360") { url in
            let video = try await SphericalVideo.open(url)
            async let first = video.loadMotion()
            async let second = video.loadMotion()
            let results = try await [first, second]
            #expect(results == [nil, nil])
        }
    }

    @Test func theSameFromAnAssetAndByHand() async throws {
        try await withFile(Self.faces, named: "GS010001.360") { url in
            let opened = try await SphericalVideo.open(url).inspection
            let asset = AVURLAsset(url: url, options: SphericalAssetProbe.assetOptions(pathExtension: "360"))
            let request = try #require(try await SphericalAssetProbe.request(for: asset, pathExtension: "360"))
            let fromAsset = try request.inspect(reading: LocalSphericalByteSource(url: url))
            let byHand = try inspectAndReadMotion(SphericalDataSource(Self.faces), knownExtension: "360", tracks: request.videoTracks)
            #expect(opened.outcome == fromAsset.outcome && opened.outcome == byHand.outcome)
            #expect(opened.request == request && byHand.request == request)
        }
    }

    @Test func trackIDsAreTheCallers() throws {
        let inspection = try inspectOriginal(SphericalDataSource(Data()))
        #expect(inspection.layout?.lensTrackIDs == [6, 1])
        let metadata = try metadataOnly(Self.sphere)
        #expect(metadata?.projection == .equirectangular(.full))
        #expect(try metadataOnly(SyntheticMP4.file()) == nil)
    }
}
