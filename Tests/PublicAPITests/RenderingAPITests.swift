//
//  RenderingAPITests.swift
//  PublicAPITests
//
//  From an asset and its layout to a picture, with a plain `import`: a player item
//  that is stitched, a turned view and a thumbnail, for each kind of layout, and
//  what else a caller can ask of a stitch.
//

import AVFoundation
import CoreImage
import Foundation
import Synchronization
import Testing
import Trimly360Kit

// MARK: - The example of the documentation

/// Its lines as they stand there, and their results.
@MainActor
func previewAndThumbnail(
    asset: AVAsset, layout: SphericalLayout
) async throws -> (item: AVPlayerItem, view: LiveSphericalView<Never>, thumbnail: CGImage) {
    let playable = try await SphericalComposition.playableAsset(from: asset, layout: layout)
    let view = LiveSphericalView()
    let composition = try await SphericalComposition.videoComposition(
        for: playable, layout: layout, liveView: view,
        renderSize: SphericalComposition.previewRenderSize, configuration: SphericalRenderConfiguration.sourceColor
    )
    let item = AVPlayerItem(asset: playable)
    item.videoComposition = composition

    let thumbnail = try await SphericalStillComposition.frontThumbnail(
        from: asset, layout: layout, maximumSize: CGSize(width: 512, height: 288),
        configuration: SphericalRenderConfiguration.sourceColor
    )
    return (item, view, thumbnail)
}

/// Turns once round the horizon, whoever asks.
struct Turntable: SphericalViewSource {
    let secondsPerTurn: Double
    var motion: SphericalMotionCorrection? { nil }

    func view(at seconds: Double) -> SphericalView {
        SphericalView(yawDegrees: seconds / secondsPerTurn * 360)
    }
}

// MARK: - What it gives

@Suite(.enabled(if: canStitch, "This machine has no GPU that runs the stitch kernels."))
struct RenderingAPITests {
    /// The codec, 4:2:0 and a conversion between colour spaces come between.
    private func isClose(_ shown: SIMD3<Double>, _ expected: SIMD3<Double>) -> Bool {
        let off = shown - expected
        return max(abs(off.x), abs(off.y), abs(off.z)) < 8
    }

    @Test(arguments: [PaintedVideo.fisheyes, .faces, .sphere])
    @MainActor
    func aFrameATurnAndAThumbnail(_ video: PaintedVideo) async throws {
        let layout = try video.layout()
        try await video.withAsset { @MainActor asset in
            let (item, view, thumbnail) = try await previewAndThumbnail(asset: asset, layout: layout)
            #expect(item.videoComposition?.renderSize == CGSize(width: 1920, height: 1080))
            let front = try video.colour(at: .front, layout: layout)
            let ahead = try await middle(of: item)
            #expect(isClose(ahead, front), "ahead \(ahead), painted \(front)")

            for turned in [SphericalView(yawDegrees: 60, pitchDegrees: 20), .back, .init(yawDegrees: -120, pitchDegrees: -35)] {
                view.draft = .point(turned, on: view.editTarget(at: 0), at: 0)
                let expected = try video.colour(at: turned, layout: layout)
                let shown = try await middle(of: item)
                #expect(isClose(shown, expected), "\(turned): shows \(shown), painted \(expected)")
                #expect(!isClose(expected, front), "the picture must tell the views apart")
            }

            #expect(thumbnail.width == 512 && thumbnail.height == 288)
            let small = try middle(of: thumbnail)
            #expect(isClose(small, front), "thumbnail \(small), painted \(front)")
        }
    }

    @Test func aViewOfTheCallersOwn() async throws {
        let video = PaintedVideo.sphere
        let layout = try video.layout()
        try await video.withAsset { asset in
            let playable = try await SphericalComposition.playableAsset(from: asset, layout: layout)
            let table = Turntable(secondsPerTurn: 0.4)
            let generator = AVAssetImageGenerator(asset: playable)
            generator.videoComposition = try await SphericalComposition.videoComposition(
                for: playable, layout: layout, liveView: table, renderSize: CGSize(width: 320, height: 180),
                configuration: SphericalRenderConfiguration.sourceColor
            )
            generator.requestedTimeToleranceBefore = .zero
            generator.requestedTimeToleranceAfter = .zero
            for frame in 0..<3 {
                let time = CMTime(value: CMTimeValue(frame), timescale: 30)
                let shown = try middle(of: try await generator.image(at: time).image)
                let expected = try video.colour(at: SphericalView(yawDegrees: Double(frame) * 30), layout: layout)
                #expect(isClose(shown, expected), "frame \(frame): shows \(shown), painted \(expected)")
            }
        }
    }

    @Test func severalViewsFromOneDecode() async throws {
        let video = PaintedVideo.fisheyes
        let layout = try video.layout()
        // Away from the seam, where two lenses would be blended.
        let looks = [SphericalView.front, .init(yawDegrees: 40, pitchDegrees: 10), .back, .init(yawDegrees: -140, pitchDegrees: -20)]
        let atlas = SphericalViewAtlas(views: looks, tileWidth: 160, tileHeight: 160)
        let views = SphericalFrameViews.atlas(atlas)
        #expect(views.atlas == atlas && views.frameAspect > 0 && atlas.width == 320 && atlas.height == 320)
        let tiles = try await video.withAsset { asset in
            let (playable, composition) = try await SphericalStillComposition.stitch(
                from: asset, spec: SphericalRenderSpec(layout: layout, defaultPath: .init(.front), exportMode: .reframed(aspect: .square)).frameSpec, context: .none, views: views,
                size: CGSize(width: atlas.width, height: atlas.height), configuration: SphericalRenderConfiguration.sourceColor
            )
            let generator = AVAssetImageGenerator(asset: playable)
            generator.videoComposition = composition
            return try #require(atlas.tiles(of: try await generator.image(at: .zero).image))
        }
        #expect(tiles.count == 4)
        for (tile, view) in zip(tiles, looks) {
            #expect(isClose(try middle(of: tile), try video.colour(at: view, layout: layout)), "\(view)")
        }
    }

    /// A shape and a long edge that are none of the named ones, through a render spec.
    @Test(arguments: [(4, 5, 1350, 1080, 1350), (32, 9, 1280, 1280, 360)])
    func aFrameOfTheCallersOwn(width: Int, height: Int, longEdge: Int, pixelsWide: Int, pixelsHigh: Int) async throws {
        let video = PaintedVideo.sphere
        let layout = try video.layout()
        let aspect = try #require(ReframedAspect(width: width, height: height))
        let resolution = try #require(ReframedResolution(longEdge: longEdge))
        let spec = SphericalRenderSpec(
            layout: layout, defaultPath: SphericalViewPath(.front), exportMode: .reframed(aspect: aspect, resolution: resolution)
        )
        #expect(spec.renderSize == RenderSize(width: pixelsWide, height: pixelsHigh))
        let whole = CMTimeRange(start: .zero, duration: CMTime(value: 3, timescale: 30))
        let picture = try await video.withAsset { asset in
            let made = try await exportComposition(of: asset, as: spec, clip: nil, range: whole)
            #expect(made.composition.renderSize == CGSize(width: pixelsWide, height: pixelsHigh))
            let generator = AVAssetImageGenerator(asset: made.asset)
            generator.videoComposition = made.composition
            return try await generator.image(at: .zero).image
        }
        #expect(picture.width == pixelsWide && picture.height == pixelsHigh)
        // The default view is 90° across a 16:9 frame: half a width of 1 on the
        // image plane, at unit distance. A frame of another shape has the same
        // height there, so most of the way to its right edge looks this far right.
        let toTheSide = 0.9
        let yaw = atan(toTheSide * aspect.viewportTangentScale) * 180 / .pi
        for (share, view) in [(0.0, SphericalView.front), (toTheSide, SphericalView(yawDegrees: yaw))] {
            let spot = CGRect(x: Int((1 + share) / 2 * Double(pixelsWide)) - 1, y: pixelsHigh / 2 - 1, width: 2, height: 2)
            let shown = try middle(of: try #require(picture.cropping(to: spot)))
            let expected = try video.colour(at: view, layout: layout)
            #expect(isClose(shown, expected), "\(share) of the way: \(shown), painted \(expected)")
        }
    }

    /// A caller's colour: asked once, told what it is for, and run on every frame.
    @Test func aCallersOwnStep() async throws {
        let video = PaintedVideo.sphere
        let layout = try video.layout()
        let asked = Mutex(0)
        let own: SphericalRenderConfiguration.Provider = { track, budget in
            asked.withLock { $0 += 1 }
            #expect(track.mediaType == .video)
            #expect(budget.memoryTargetMegabytes > 0)
            let space = try #require(CGColorSpace(name: CGColorSpace.coreMedia709))
            return SphericalRenderConfiguration(
                colorProperties: nil, isHDR: false, rendersHalfFloat: false, outputColorSpace: space,
                context: CIContext(options: [.memoryTarget: budget.memoryTargetMegabytes]),
                process: { picture, _ in CIImage(color: .black).cropped(to: picture.extent) }
            )
        }
        let shown = try await video.withAsset { asset in
            try middle(of: try await SphericalStillComposition.frontThumbnail(
                from: asset, layout: layout, maximumSize: CGSize(width: 64, height: 36), configuration: own
            ))
        }
        #expect(shown == SIMD3(0, 0, 0))
        #expect(asked.withLock { $0 } == 1)
    }

    @Test func whyThereIsNoPicture() async throws {
        let fisheyes = try PaintedVideo.fisheyes.layout()
        try await PaintedVideo.sphere.withAsset { asset in
            do {
                _ = try await SphericalComposition.playableAsset(from: asset, layout: fisheyes)
                Issue.record("a lens track is missing")
            } catch let error as SphericalCompositionError {
                switch error {
                case .missingTrack(let id): #expect(fisheyes.lensTrackIDs.contains(id))
                case .noVideoTrack, .kernelUnavailable: Issue.record("\(error.description)")
                }
            }
        }
        let late = SphericalCompositorError.missingSourceFrames(2)
        #expect(!late.description.isEmpty && late != .wrongInstruction && late != .noOutputBuffer)
        #expect(!((late as any Error) is any LocalizedError))
    }
}

/// What needs no GPU.
struct RenderingFactsAPITests {
    @Test func whatAStitchReads() throws {
        let lenses = try PaintedVideo.fisheyes.layout()
        #expect(SphericalComposition.readTrackIDs(for: lenses, videoTrackIDs: [1, 2]) == lenses.lensTrackIDs)
        #expect(SphericalComposition.readTrackIDs(for: .equirectangular(.full), videoTrackIDs: [4, 5]) == [4])
        #expect(SphericalComposition.maximumSourceFrameGap.seconds == 0.1)
        for audio in [SphericalComposition.AudioTracks.played, .exported, .none] { _ = audio }
    }

    @Test func theSizesOfStills() {
        #expect(SphericalStillComposition.viewportSize(fitting: CGSize(width: 320, height: 320)) == CGSize(width: 320, height: 180))
        #expect(SphericalStillComposition.viewportSize(fitting: CGSize(width: 320, height: 200), aspect: 1) == CGSize(width: 200, height: 200))
        let icon = SphericalStillComposition.thumbnailSize(fitting: CGSize(width: 1024, height: 1024), scale: 2)
        #expect(icon.points.width == 1024 && icon.pixels.width == 1024)
        #expect(SphericalFrameViews.fixed(.front).frameAspect == 16.0 / 9)
        #expect(SphericalFrameViews.square(.front).frameAspect == 1)
        #expect(SphericalFrameViews.clip(nil, defaultPath: .init(.up)) == .fixed(.up))
        // Clips with ids of any type, which the picture does not depend on.
        func views<ID: Hashable & Sendable>(_ id: ID) -> SphericalFrameViews {
            .timeline(SphericalViewTimeline(entries: [.init(id: id, start: 0, end: 1, path: .init(.left))], defaultPath: .init(.front)))
        }
        #expect(views("a") == views(UUID()) && views(7) == views("b") && views(0).frameAspect == 16.0 / 9)
    }

    @Test func howAStillIsLevelled() throws {
        let read = SphericalTelemetrySource { nil }
        for context in [SphericalStillContext.none, .levelled(read), .showing(nil)] {
            switch context {
            case .levelled, .showing: break
            }
        }
    }

    @Test func oneAtATime() async throws {
        let gate = SphericalDecodeGate(limit: 1)
        let running = Running()
        try await withThrowingTaskGroup(of: Void.self) { group in
            for _ in 0..<4 {
                group.addTask {
                    try await gate.withPermit {
                        #expect(running.count.withLock { $0 += 1; return $0 } == 1)
                        await Task.yield()
                        running.count.withLock { $0 -= 1 }
                    }
                }
            }
            try await group.waitForAll()
        }
    }

    @Test func aSinkForMessages() {
        SphericalLog.setSink { level, category, message in
            switch level {
            case .debug, .info, .error: _ = (category == .media || category == .export, message)
            }
        }
        SphericalLog.setSink(nil)
    }
}

/// In a class, because Swift 6.3 refuses a task group whose tasks capture a local `Mutex`.
private nonisolated final class Running: Sendable {
    let count = Mutex(0)
}

struct ExportCoverageTests {
    @Test func gapsAndMissingTracks() async throws {
        try await PaintedVideo.sphere.withAsset { asset in
            func time(_ ms: Int64) -> CMTime { CMTime(value: ms, timescale: 1000) }
            let source = try #require(try await asset.loadTracks(withMediaType: .video).first)
            let part = CMTimeRange(start: .zero, duration: time(50))
            let sphere = SphericalLayout.equirectangular(.full)
            let lenses = try PaintedVideo.fisheyes.layout()
            await #expect(throws: SphericalCompositorError.missingSourceFrames(2)) {
                try await SphericalComposition.validateCoverage(of: asset, layout: lenses, in: part)
            }
            let empty = AVMutableComposition()
            _ = try #require(empty.addMutableTrack(withMediaType: .video, preferredTrackID: 1))
            await #expect(throws: SphericalCompositorError.missingSourceFrames(1)) {
                try await SphericalComposition.validateCoverage(of: empty, layout: sphere, in: part)
            }
            for gap: Int64 in [100, 101] {
                let movie = AVMutableComposition()
                let track = try #require(movie.addMutableTrack(withMediaType: .video, preferredTrackID: 1))
                try track.insertTimeRange(part, of: source, at: .zero)
                try track.insertTimeRange(part, of: source, at: time(50 + gap))
                let range = CMTimeRange(start: .zero, duration: time(100 + gap))
                if gap == 100 {
                    try await SphericalComposition.validateCoverage(of: movie, layout: sphere, in: range)
                } else {
                    await #expect(throws: SphericalCompositorError.missingSourceFrames(1)) {
                        try await SphericalComposition.validateCoverage(of: movie, layout: sphere, in: range)
                    }
                }
            }
        }
    }
}
