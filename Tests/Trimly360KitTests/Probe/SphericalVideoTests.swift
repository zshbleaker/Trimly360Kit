//
//  SphericalVideoTests.swift
//  Trimly360KitTests
//
//  `SphericalVideo.open` on made-up files: that every outcome reaches the caller,
//  that it answers as the steps done by hand do, and how long it keeps a file open.
//

import TrimlyMediaKitTestSupport
@_spi(Trimly360Kit) import TrimlyMediaKit
import AVFoundation
import Foundation
import Testing
@testable import Trimly360Kit

struct SphericalVideoTests {
    private typealias Track = SphericalVideoTrack
    private typealias M = MP4Fixture

    private static func open(_ data: Data, _ pathExtension: String) async throws -> SphericalInspection {
        let file = try TemporaryFile(data, extension: pathExtension)
        let inspection = try await SphericalVideo.open(file.url).inspection
        // Until here the file must not be removed.
        return withExtendedLifetime(file) { inspection }
    }

    // MARK: - Outcomes

    @Test func rawRecordings() async throws {
        let insta360 = try await Self.open(PlayableMovie.insta360(), "INSV")
        #expect(insta360.rawFormatHint == .insta360)
        #expect(insta360.layout?.cameraName == Insta360Stub.x5Model)
        #expect(insta360.request?.videoTracks == [Track(id: 1, width: 3840, height: 3840), Track(id: 2, width: 3840, height: 3840)])

        // The disabled second track counts.
        let dji = try await Self.open(PlayableMovie.dji(), "osv")
        #expect(dji.rawFormatHint == .dji)
        #expect(dji.layout?.lensTrackIDs == [1, 2])

        let goPro = try await Self.open(PlayableMovie.goPro(), "360")
        #expect(goPro.rawFormatHint == .goPro)
        #expect(goPro.layout?.lensTrackIDs == [1, 6])
    }

    @Test func finishedVideos() async throws {
        let cases: [([UInt8], SphericalProbeOutcome)] = [
            (M.sv3dEquirectangular(), .supported(.equirectangular(.full))),
            (M.st3d(stereoMode: 1) + M.sv3dEquirectangular(), .unsupported(.stereoPacking)),
            (M.sv3dProjection(M.fullBox("cbmp", M.zeros(8))), .unsupported(.cubemap)),
            (M.sv3dProjection(M.mshp()), .unsupported(.mesh)),
            (M.sv3dEquirectangular(left: 0.5, right: 0.5), .unsupported(.invalidBounds)),
            (M.st3d(stereoMode: 1), .noEvidence),
            ([], .noEvidence),
        ]
        for (boxes, outcome) in cases {
            let inspection = try await Self.open(PlayableMovie.stitched(boxes), "mp4")
            #expect(inspection.outcome == outcome)
            #expect(inspection.request?.pathExtension == "mp4")
            #expect((inspection.metadata == nil) == boxes.isEmpty)
        }
    }

    @Test func aDeclarationDecidesWithoutTheBytes() async throws {
        let cases: [([UInt8], SphericalProbeOutcome)] = [
            (PlayableMovie.declaration("equi"), .supported(.equirectangular(.full))),
            (PlayableMovie.declaration("hequ"), .supported(.equirectangular(.frontHalf))),
            (PlayableMovie.declaration("equi", packing: "side"), .unsupported(.stereoPacking)),
        ]
        for (boxes, outcome) in cases {
            let file = try TemporaryFile(PlayableMovie.stitched(boxes), extension: "mov")
            let video = try await SphericalVideo.open(file.url) { _ in
                Issue.record("the bytes are not needed")
                return MediaDataSource(Data())
            }
            #expect(video.inspection.outcome == outcome)
            #expect(video.inspection.metadata == nil)
        }
    }

    @Test func theExtensionChoosesTheRules() async throws {
        // A finished video named as a recording fits no camera's tracks, and is not read again as something else.
        let sphere = PlayableMovie.stitched(M.sv3dEquirectangular())
        #expect(try await Self.open(sphere, "360").outcome == .unsupported(.rawTrackLayout))
        // A 2:1 picture is also what an Insta360 with both lenses side by side has, so this name is believed.
        let believed = try await Self.open(sphere, "insv")
        #expect(believed.layout.flatMap(Self.calibrationSource) == .nominal)
        // A recording named as a finished video says nothing about itself.
        #expect(try await Self.open(PlayableMovie.insta360(), "mp4").outcome == .noEvidence)
        // Without a name that can be right, the file is not looked at.
        for url in ["/nonexistent/movie", "/nonexistent/movie.mkv", "/nonexistent/photo.insp"].map({ URL(fileURLWithPath: $0) }) {
            let inspection = try await SphericalVideo.open(url).inspection
            #expect(inspection.outcome == .notProbed(.unsupportedExtension))
            #expect(inspection.request == nil && inspection.rawFormatHint == nil)
        }
    }

    @Test(arguments: ["mp4", "insv"])
    func aMovieWithoutVideo(_ pathExtension: String) async throws {
        let inspection = try await Self.open(PlayableMovie.file([]), pathExtension)
        #expect(inspection.outcome == .notProbed(.noVideoTrack))
        #expect(inspection.request == nil)
    }

    // MARK: - One answer, however it is asked for

    @Test func theSameAnswerAsByHand() async throws {
        let squares = [Track(id: 1, width: 3840, height: 3840), Track(id: 2, width: 3840, height: 3840)]
        let wide = [Track(id: 1, width: 3840, height: 1920)]
        let samples: [(data: Data, pathExtension: String, tracks: [Track], calibration: CalibrationSource?)] = [
            (PlayableMovie.insta360(), "insv", squares, .file),
            (PlayableMovie.insta360(withTrailer: false), "insv", squares, .nominal),
            (PlayableMovie.dji(), "osv", squares, .file),
            (PlayableMovie.goPro(), "360", [Track(id: 1, width: 4096, height: 1344), Track(id: 6, width: 4096, height: 1344)], nil),
            (PlayableMovie.stitched(M.st3d(stereoMode: 0), M.sv3dEquirectangular(top: 0.1)), "mp4", wide, nil),
            (PlayableMovie.stitched(M.sv3dProjection(M.mshp())), "mov", wide, nil),
        ]
        for sample in samples {
            let file = try TemporaryFile(sample.data, extension: sample.pathExtension)
            let opened = try await SphericalVideo.open(file.url).inspection

            let asset = AVURLAsset(url: file.url, options: SphericalAssetProbe.assetOptions(pathExtension: sample.pathExtension))
            let request = try #require(try await SphericalAssetProbe.request(for: asset, pathExtension: sample.pathExtension))
            let fromAsset = try request.inspect(reading: LocalMediaByteSource(url: file.url))

            let byHand = try SphericalProbeRequest(pathExtension: sample.pathExtension, videoTracks: sample.tracks)
                .inspect(reading: MediaDataSource(sample.data))

            for other in [fromAsset, byHand] {
                #expect(opened.outcome == other.outcome)
                #expect(opened.request == other.request)
                #expect(opened.metadata == other.metadata)
                #expect(opened.layout?.lensTrackIDs == other.layout?.lensTrackIDs)
            }
            #expect(opened.layout.flatMap(Self.calibrationSource) == sample.calibration)
        }
    }

    private static func calibrationSource(_ layout: SphericalLayout) -> CalibrationSource? {
        if case let .dualFisheye(_, calibration) = layout { return calibration.source }
        return nil
    }

    // MARK: - Telemetry

    @Test func telemetryIsReadOnEveryCall() async throws {
        let data = PlayableMovie.insta360()
        let file = try TemporaryFile(data, extension: "insv")
        let source = RecordingByteSource(data)
        let video = try await SphericalVideo.open(file.url) { _ in source }
        let probed = source.reads.count
        let first = try #require(try await video.loadMotion())
        let read = source.reads.count - probed
        #expect(read > 0)
        #expect(try await video.loadMotion() == first)
        #expect(source.reads.count == probed + 2 * read)
        let layout = try #require(video.inspection.layout)
        #expect(try SphericalMotionReader.read(MediaDataSource(data), layout: layout) == first)
        #expect(first.track?.isTruncated == false)
    }

    @Test func withoutTelemetryNothingIsRead() async throws {
        // A finished video, a recording without its trailer, a file without a layout.
        for (data, pathExtension) in [
            (PlayableMovie.stitched(M.sv3dEquirectangular()), "mp4"),
            (PlayableMovie.insta360(withTrailer: false), "insv"),
            (PlayableMovie.stitched(), "osv"),
        ] {
            let file = try TemporaryFile(data, extension: pathExtension)
            let source = RecordingByteSource(data)
            let video = try await SphericalVideo.open(file.url) { _ in source }
            let probed = source.reads.count
            #expect(probed > 0)
            #expect(try await video.loadMotion() == nil)
            #expect(source.reads.count == probed)
        }
        // Telemetry is possible here, but the file has none.
        let goPro = try TemporaryFile(PlayableMovie.goPro(), extension: "360")
        #expect(try await SphericalVideo.open(goPro.url).loadMotion() == nil)
    }

    // MARK: - The open file

    @Test func theInspectionAloneKeepsNoFileOpen() async throws {
        let file = try TemporaryFile(PlayableMovie.insta360(), extension: "insv")
        var video: SphericalVideo? = try await SphericalVideo.open(file.url)
        let inspection = try #require(video?.inspection)
        #expect(try await settles { try file.openDescriptors() == 1 })
        video = nil
        #expect(try await settles { try file.openDescriptors() == 0 })
        #expect(inspection.layout != nil)
    }

    @Test func aFileWithoutTelemetryIsClosedAtOnce() async throws {
        let file = try TemporaryFile(PlayableMovie.stitched(M.sv3dEquirectangular()), extension: "mp4")
        let video = try await SphericalVideo.open(file.url)
        #expect(try await settles { try file.openDescriptors() == 0 })
        #expect(video.inspection.layout != nil)
    }

    // MARK: - The kept asset

    private static let withALayout: [(data: Data, pathExtension: String)] = [
        (PlayableMovie.insta360(), "insv"), (PlayableMovie.dji(), "OSV"), (PlayableMovie.goPro(), "360"),
        (PlayableMovie.stitched(PlayableMovie.declaration("equi")), "mov"),
        (PlayableMovie.stitched(M.sv3dEquirectangular()), "mp4"),
    ]

    @Test func theKeptAssetIsTheProbedOne() async throws {
        for (data, pathExtension) in Self.withALayout {
            let file = try TemporaryFile(data, extension: pathExtension)
            let video = try await SphericalVideo.open(file.url, keepingAsset: true)
            let asset = try #require(video.asset)
            #expect(asset.url == file.url)
            // The tracks are there without loading them again.
            guard case let .loaded(tracks) = asset.status(of: .tracks) else {
                Issue.record("\(pathExtension): the tracks are not loaded")
                continue
            }
            #expect(tracks.map(\.trackID) == video.inspection.request?.videoTracks.map(\.id))
            let copy = video
            #expect(copy.asset === asset)
        }
    }

    @Test func theAssetIsKeptOnlyWhenAskedFor() async throws {
        for (data, pathExtension) in Self.withALayout {
            let file = try TemporaryFile(data, extension: pathExtension)
            let video = try await SphericalVideo.open(file.url)
            #expect(video.inspection.layout != nil && video.asset == nil)
        }
    }

    @Test func withoutALayoutNoAssetIsKept() async throws {
        #expect(try await SphericalVideo.open(URL(fileURLWithPath: "/nonexistent/movie.mkv"), keepingAsset: true).asset == nil)
        for (data, pathExtension) in [
            (PlayableMovie.file([]), "mp4"), (PlayableMovie.stitched(), "mp4"), (PlayableMovie.stitched(), "osv"),
            (PlayableMovie.stitched(PlayableMovie.declaration("equi", packing: "side")), "mov"),
        ] {
            let file = try TemporaryFile(data, extension: pathExtension)
            let video = try await SphericalVideo.open(file.url, keepingAsset: true)
            #expect(video.inspection.layout == nil && video.asset == nil)
            // The value is still held, and does not keep the file open.
            #expect(try await settles { try file.openDescriptors() == 0 })
            withExtendedLifetime(video) {}
        }
    }

    /// The asset alone holds the file, also after the video is gone.
    @Test(arguments: ["mp4", "insv"])
    func aKeptAssetKeepsTheFileOpen(_ pathExtension: String) async throws {
        let data = pathExtension == "insv" ? PlayableMovie.insta360() : PlayableMovie.stitched(M.sv3dEquirectangular())
        let file = try TemporaryFile(data, extension: pathExtension)
        var video: SphericalVideo? = try await SphericalVideo.open(file.url, keepingAsset: true)
        var asset = video?.asset
        #expect(try file.openDescriptors() > 0)
        video = nil
        #expect(try await asset?.load(.tracks).isEmpty == false)
        #expect(try file.openDescriptors() > 0)
        asset = nil
        #expect(try await settles { try file.openDescriptors() == 0 })
    }

    // MARK: - Errors

    @Test func theErrorsOfTheSourceComeThrough() async throws {
        struct Broken: Error, Equatable {}
        let file = try TemporaryFile(PlayableMovie.insta360(), extension: "insv")
        await #expect(throws: Broken()) { try await SphericalVideo.open(file.url) { _ in throw Broken() } }

        let source = GatedSource(PlayableMovie.insta360())
        let video = try await SphericalVideo.open(file.url) { _ in source }
        source.fail(with: Broken())
        await #expect(throws: Broken()) { try await video.loadMotion() }
        await #expect(throws: Broken()) { try await SphericalVideo.open(file.url) { _ in source } }
    }

    /// Also for the extensions AVFoundation has to be told about.
    @Test(arguments: ["insv", "osv", "360", "mp4", "mov"])
    func aFileThatCannotBeOpened(_ pathExtension: String) async throws {
        let missing = FileManager.default.temporaryDirectory.appendingPathComponent("trimly360-\(UUID().uuidString).\(pathExtension)")
        await #expect(throws: (any Error).self) { try await SphericalVideo.open(missing) }
        let noMovie = try TemporaryFile(Data(repeating: 7, count: 4096), extension: pathExtension)
        await #expect(throws: (any Error).self) { try await SphericalVideo.open(noMovie.url) }
        let locked = try TemporaryFile(PlayableMovie.insta360(), extension: pathExtension)
        try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: locked.url.path)
        await #expect(throws: (any Error).self) { try await SphericalVideo.open(locked.url) }
    }

    // MARK: - Cancellation

    @Test func aCancelledTaskOpensNothing() async throws {
        let file = try TemporaryFile(PlayableMovie.insta360(), extension: "insv")
        let video = try await SphericalVideo.open(file.url)
        let task = Task {
            while !Task.isCancelled { await Task.yield() }
            await #expect(throws: CancellationError.self) {
                try await SphericalVideo.open(file.url) { _ in
                    Issue.record("the file must not be opened")
                    return MediaDataSource(Data())
                }
            }
            await #expect(throws: CancellationError.self) { try await video.loadMotion() }
        }
        task.cancel()
        await task.value
    }

    @Test func cancelledWhileProbing() async throws {
        let file = try TemporaryFile(PlayableMovie.insta360(), extension: "insv")
        let source = GatedSource(PlayableMovie.insta360())
        source.close()
        let task = Task { try await SphericalVideo.open(file.url) { _ in source } }
        #expect(try await settles { source.isWaiting })
        task.cancel()
        source.open()
        await #expect(throws: CancellationError.self) { try await task.value }
    }

    /// The read goes on after the task is cancelled and nothing else holds the
    /// video, so the file has to stay open until it is done.
    @Test func cancelledWhileReadingTelemetry() async throws {
        let file = try TemporaryFile(PlayableMovie.insta360(), extension: "insv")
        let gate = GatedSource.Gate()
        var video: SphericalVideo? = try await SphericalVideo.open(file.url) {
            GatedSource(try LocalMediaByteSource(url: $0), gate: gate)
        }
        gate.close()
        let task = Task { [video] in try await video?.loadMotion() }
        video = nil
        #expect(try await settles { gate.isWaiting })
        task.cancel()
        #expect(try file.openDescriptors() == 1)
        gate.open()
        await #expect(throws: CancellationError.self) { try await task.value }
        // The reads after the gate reached the open file, and it is closed now.
        #expect(gate.failures == 0)
        #expect(try await settles { try file.openDescriptors() == 0 })
    }
}
