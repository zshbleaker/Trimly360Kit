//
//  SphericalCompositorTests.swift
//  Trimly360KitTests
//
//  The whole chain: a real two-track movie of pattern lens frames, read through
//  `SphericalComposition.playableAsset` + `videoComposition` (the custom
//  `SphericalCompositor`) by an `AVAssetReaderVideoCompositionOutput`, gives the
//  frame the CPU reference stitches — through the view the live box holds, with a
//  disabled lens track still read, a lens track one frame short still composed,
//  and the caller's own colour and per-frame step applied.
//

import TrimlyMediaKitTestSupport
@_spi(Trimly360Kit) import TrimlyMediaKit
import AVFoundation
import CoreImage
import Foundation
import Synchronization
import Testing
@testable import Trimly360Kit

@Suite("Spherical compositor")
struct SphericalCompositorTests {
    private static let side = 256
    private static let renderSize = CGSize(width: 192, height: 108)

    private func x3() throws -> LensCalibration {
        var calibration = try #require(Insta360Calibration.parseV3(Insta360Stub.x3OffsetV3))
        calibration.downBody = Leveling.downBodyFromAccelerometer(Insta360Stub.x3Accelerometer)
        return calibration
    }

    private func movie(_ textures: [RGBATexture], frameCounts: [Int]? = nil, disableLastTrack: Bool = false) async throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("spherical-pattern-\(UUID().uuidString).mov")
        try await SphericalPatternMovie.write(textures, frameCounts: frameCounts, disableLastTrack: disableLastTrack, to: url)
        return url
    }

    /// The layout of a pattern movie whose video tracks hold lens 0 then lens 1.
    private func layout(_ asset: AVAsset, _ calibration: LensCalibration) async throws -> SphericalLayout {
        let ids = try await asset.loadTracks(withMediaType: .video).map(\.trackID)
        try #require(ids.count == 2)
        return .dualFisheye(.twoTracks(lens0: ids[0], lens1: ids[1]), calibration)
    }

    private func meanDifference(_ a: [UInt8], _ b: [UInt8]) -> Double {
        var sum = 0.0
        for at in stride(from: 0, to: min(a.count, b.count), by: 4) {
            for c in 0..<3 { sum += abs(Double(a[at + c]) - Double(b[at + c])) }
        }
        return sum / Double(min(a.count, b.count) / 4 * 3)
    }

    private func reference(_ textures: [RGBATexture], _ calibration: LensCalibration, view: SphericalView) -> [UInt8] {
        ReferenceStitcher.stitch(
            textures, layout: .dualFisheye(.twoTracks(lens0: 1, lens1: 2), calibration),
            width: Int(Self.renderSize.width), height: Int(Self.renderSize.height),
            directions: .viewport(view)
        )
    }

    @Test("a composed frame of a two-track pattern movie is the CPU stitch, through the box's view", .stitchesOnGPU)
    func frameMatchesReference() async throws {
        let (calibration, textures) = try await PatternFrames.leveledX3LensPair()
        let url = try await movie(textures)
        defer { try? FileManager.default.removeItem(at: url) }
        let asset = SphericalPatternMovie.asset(at: url)
        let layout = try await layout(asset, calibration)
        let playable = try await SphericalComposition.playableAsset(from: asset, layout: layout)
        for view in [SphericalView(), SphericalView(yawDegrees: 150, pitchDegrees: -20, fovDegrees: 75)] {
            let composition = try await SphericalComposition.videoComposition(
                for: playable, layout: layout, liveView: LiveSphericalView(view), renderSize: Self.renderSize,
                configuration: SphericalRenderConfiguration.sourceColor
            )
            #expect(composition.customVideoCompositorClass == SphericalCompositor.self)
            #expect(composition.renderSize == Self.renderSize)
            #expect(composition.colorTransferFunction == AVVideoTransferFunction_ITU_R_709_2)
            let frames = try await SphericalPatternMovie.readFrames(playable, composition: composition)
            #expect(frames.count == 3)
            let first = try #require(frames.first)
            let error = meanDifference(first, reference(textures, calibration, view: view))
            // H.264 at its best quality and a 4:2:0 round trip, against a CPU stitch of the uncompressed lens
            #expect(error < 4, "view \(view): mean \(error)")
        }
    }

    @Test("two clips with different views compose each frame through the view of the clip it falls in", .stitchesOnGPU)
    func clipTimelineViews() async throws {
        let (calibration, textures) = try await PatternFrames.leveledX3LensPair()
        let url = try await movie(textures)
        defer { try? FileManager.default.removeItem(at: url) }
        let asset = SphericalPatternMovie.asset(at: url)
        let layout = try await layout(asset, calibration)
        let playable = try await SphericalComposition.playableAsset(from: asset, layout: layout)
        // Three frames at 30 fps: frame 0 in clip A, frame 1 outside every clip, frame 2 in clip B.
        let viewA = SphericalView(yawDegrees: 150, pitchDegrees: -20, fovDegrees: 75)
        let viewB = SphericalView(yawDegrees: -70, pitchDegrees: 25, fovDegrees: 100)
        let fileDefault = SphericalView()
        let box = LiveSphericalView<UUID>()
        box.timeline = SphericalViewTimeline(
            entries: [
                .init(id: UUID(), start: 0, end: 1.0 / 30, path: .init(viewA)),
                .init(id: UUID(), start: 2.0 / 30, end: 3.0 / 30, path: .init(viewB)),
            ],
            defaultPath: .init(fileDefault)
        )
        let composition = try await SphericalComposition.videoComposition(
            for: playable, layout: layout, liveView: box, renderSize: Self.renderSize,
            configuration: SphericalRenderConfiguration.sourceColor
        )
        let frames = try await SphericalPatternMovie.readFrames(playable, composition: composition)
        try #require(frames.count == 3)
        for (frame, view) in zip(frames, [viewA, fileDefault, viewB]) {
            let error = meanDifference(frame, reference(textures, calibration, view: view))
            #expect(error < 4, "view \(view): mean \(error)")
        }
        // The orientations really differ, so the test can tell them apart.
        #expect(meanDifference(frames[0], frames[2]) > 10)
    }

    @Test("GoPro composition samples the read gravity at each frame's source time", .stitchesOnGPU)
    func goProGravityUsesCompositionTime() async throws {
        var geometry = GoProEACGeometry(trackWidth: 208, trackHeight: 64)
        let nominal = Mat3([1, 0, 0, 0, -1, 0, 0, 0, 1])
        let textures = (0..<2).map { PatternFrames.eacTrack(geometry, texture: $0, viewToCamera: nominal) }
        let url = try await movie(textures)
        defer { try? FileManager.default.removeItem(at: url) }
        let asset = SphericalPatternMovie.asset(at: url)
        let ids = try await asset.loadTracks(withMediaType: .video).map(\.trackID)
        try #require(ids.count == 2)
        let gravity = GoProGravityTimeline(samples: [
            .init(time: 0, down: Vec3(0, -0.6, 0.8)),
            .init(time: 1.0 / 30, down: Vec3(0.6, -0.8, 0)),
            .init(time: 2.0 / 30, down: Vec3(0, -1, 0)),
        ])
        geometry.startDown = gravity.samples[0].down
        let layout = SphericalLayout.goProEAC(geometry, faceTracks: .init(first: ids[0], second: ids[1]))
        let motion = SphericalMotionCorrection.resolve(.default, layout: layout, data: SphericalMotionData(track: nil, gravity: gravity))
        let playable = try await SphericalComposition.playableAsset(from: asset, layout: layout)
        let view = SphericalView(yawDegrees: 30, pitchDegrees: 20)
        let composition = try await SphericalComposition.videoComposition(
            for: playable, layout: layout, liveView: LiveSphericalView(view, motion: motion), renderSize: Self.renderSize,
            configuration: SphericalRenderConfiguration.sourceColor
        )
        let frames = try await SphericalPatternMovie.readFrames(playable, composition: composition)
        try #require(frames.count == 3)
        // Explicit independent matrices make a compositor stuck at time 0 fail.
        let expected = [Mat3([1, 0, 0, 0, -0.6, 0.8, 0, 0.8, 0.6]),
                        Mat3([0.8, 0.6, 0, 0.6, -0.8, 0, 0, 0, 1]), nominal]
        for ((frame, matrix), sample) in zip(zip(frames, expected), gravity.samples) {
            // The reference is levelled by that frame's gravity as its start's.
            var levelled = geometry
            levelled.startDown = sample.down
            #expect(Approx.equal(levelled.viewToCamera, matrix, tolerance: 1e-12))
            let reference = ReferenceStitcher.stitch(
                textures, layout: .goProEAC(levelled, faceTracks: .init(first: ids[0], second: ids[1])),
                width: Int(Self.renderSize.width), height: Int(Self.renderSize.height), directions: .viewport(view)
            )
            #expect(meanDifference(frame, reference) < 4)
        }
        #expect(meanDifference(frames[0], frames[2]) > 10)
    }

    @Test("a disabled lens track (as DJI writes its second lens) is read all the same", .stitchesOnGPU)
    func disabledLensTrack() async throws {
        let (calibration, textures) = try await PatternFrames.leveledX3LensPair()
        let url = try await movie(textures, disableLastTrack: true)
        defer { try? FileManager.default.removeItem(at: url) }
        let asset = SphericalPatternMovie.asset(at: url)
        let tracks = try await asset.loadTracks(withMediaType: .video)
        #expect(try await tracks.last?.load(.isEnabled) == false)
        let layout = try await layout(asset, calibration)
        let playable = try await SphericalComposition.playableAsset(from: asset, layout: layout)
        // The ids the layout was probed with are the ids the composition reads
        #expect(try await playable.loadTracks(withMediaType: .video).map(\.trackID) == layout.lensTrackIDs)
        let composition = try await SphericalComposition.videoComposition(
            for: playable, layout: layout, liveView: LiveSphericalView(), renderSize: Self.renderSize,
            configuration: SphericalRenderConfiguration.sourceColor
        )
        let first = try #require(try await SphericalPatternMovie.readFrames(playable, composition: composition).first)
        #expect(meanDifference(first, reference(textures, calibration, view: SphericalView())) < 4)
    }

    @Test("a lens track a frame short (the GoPro tail) still composes every frame", .stitchesOnGPU)
    func shortLensTrack() async throws {
        let (calibration, textures) = try await PatternFrames.leveledX3LensPair()
        let url = try await movie(textures, frameCounts: [4, 4])
        defer { try? FileManager.default.removeItem(at: url) }
        let asset = SphericalPatternMovie.asset(at: url)
        let layout = try await layout(asset, calibration)
        let playable = try await SphericalComposition.playableAsset(from: asset, layout: layout)
        // The writer stretches a short track to the session's end, so cut lens 1's last frame out here. Measured
        // on macOS 27.2: AVFoundation still hands the compositor lens 1's last frame at that time, so this does
        // not reach `SourceFrameFallback` (its rules are `SourceFrameFallbackTests`). What it pins: no frame fails
        // or goes missing.
        let composed = try #require(playable as? AVMutableComposition)
        let lens1 = try #require(composed.track(withTrackID: layout.lensTrackIDs[1]))
        lens1.removeTimeRange(CMTimeRange(start: CMTime(value: 3, timescale: 30), end: CMTime(value: 4, timescale: 30)))
        #expect(lens1.timeRange.end == CMTime(value: 3, timescale: 30))
        let composition = try await SphericalComposition.videoComposition(
            for: playable, layout: layout, liveView: LiveSphericalView(), renderSize: Self.renderSize,
            configuration: SphericalRenderConfiguration.sourceColor
        )
        let frames = try await SphericalPatternMovie.readFrames(playable, composition: composition)
        #expect(frames.count == 4)
        let last = try #require(frames.last)
        #expect(meanDifference(last, reference(textures, calibration, view: SphericalView())) < 4)
    }

    @Test("a stitched equirectangular movie plays through the same compositor", .stitchesOnGPU)
    func equirectangularInput() async throws {
        let texture = RGBATexture(rgba: PatternFrames.equirect(width: 512, height: 256), width: 512, height: 256)
        let url = try await movie([texture])
        defer { try? FileManager.default.removeItem(at: url) }
        let asset = SphericalPatternMovie.asset(at: url)
        let layout = SphericalLayout.equirectangular(.full)
        let playable = try await SphericalComposition.playableAsset(from: asset, layout: layout)
        let view = SphericalView(yawDegrees: -60, pitchDegrees: 10, fovDegrees: 90)
        let composition = try await SphericalComposition.videoComposition(
            for: playable, layout: layout, liveView: LiveSphericalView(view), renderSize: Self.renderSize,
            configuration: SphericalRenderConfiguration.sourceColor
        )
        let first = try #require(try await SphericalPatternMovie.readFrames(playable, composition: composition).first)
        let expected = ReferenceStitcher.stitch([texture], layout: layout, width: 192, height: 108, directions: .viewport(view))
        #expect(meanDifference(first, expected) < 4)
    }

    @Test("the caller's configuration is asked once and colours every frame", .stitchesOnGPU)
    func callersConfiguration() async throws {
        let (calibration, textures) = try await PatternFrames.leveledX3LensPair()
        let url = try await movie(textures)
        defer { try? FileManager.default.removeItem(at: url) }
        let asset = SphericalPatternMovie.asset(at: url)
        let layout = try await layout(asset, calibration)
        let playable = try await SphericalComposition.playableAsset(from: asset, layout: layout)
        let asked = Mutex<[(track: CMPersistentTrackID, budget: SphericalRenderBudget)]>([])
        let processed = Mutex<[CGRect]>([])
        let composition = try await SphericalComposition.compose(
            playable, layout: layout, view: LiveSphericalView(), target: SphericalViewportTarget(),
            supersamples: true, renderSize: Self.renderSize
        ) { track, budget in
            asked.withLock { $0.append((track.trackID, budget)) }
            let context = SphericalContexts.context(output: CGColorSpace.sRGB, memoryTarget: budget.memoryTargetMegabytes)
            return SphericalRenderConfiguration(
                colorProperties: SphericalRenderConfiguration.sdr().colorProperties,
                isHDR: false, rendersHalfFloat: true,
                outputColorSpace: CGColorSpace(name: CGColorSpace.coreMedia709)!, context: context
            ) { picture, _ in
                processed.withLock { $0.append(picture.extent) }
                return CIImage(color: .white).cropped(to: picture.extent)
            }
        }
        #expect(composition.customVideoCompositorClass == SphericalDeepCompositor.self)
        let frames = try await SphericalPatternMovie.readFrames(playable, composition: composition)
        #expect(frames.count == 3)
        #expect(frames.allSatisfy { $0.allSatisfy { $0 >= 254 } }, "every frame is what the closure returned")
        let sizes = Array(repeating: CGSize(width: textures[0].width, height: textures[0].height), count: 2)
        let requests = asked.withLock { $0 }
        #expect(requests.count == 1)
        #expect(requests.first?.track == layout.lensTrackIDs[0])
        #expect(requests.first?.budget == SphericalRenderBudget(lensTextureSizes: sizes))
        // Supersampled frames are at the output's size by then.
        #expect(processed.withLock { $0 } == Array(repeating: CGRect(origin: .zero, size: Self.renderSize), count: 3))
    }

    @Test("a configuration that cannot be made fails the composition", .stitchesOnGPU)
    func failingConfiguration() async throws {
        struct Failure: Error {}
        let (calibration, textures) = try await PatternFrames.leveledX3LensPair()
        let url = try await movie(textures)
        defer { try? FileManager.default.removeItem(at: url) }
        let asset = SphericalPatternMovie.asset(at: url)
        let layout = try await layout(asset, calibration)
        await #expect(throws: Failure.self) {
            _ = try await SphericalComposition.videoComposition(
                for: asset, layout: layout, liveView: LiveSphericalView(), renderSize: Self.renderSize,
                configuration: { _, _ in throw Failure() }
            )
        }
    }

    @Test("the compositor class follows the output")
    func compositorClasses() {
        func ungraded(_ extensions: [CFString: CFString]) -> SphericalRenderConfiguration {
            let color = VideoColorInfo.classify(extensions: Dictionary(uniqueKeysWithValues: extensions.map { ($0.key as String, $0.value) }))
            return .ungraded(color, budget: .init(lensTextureSizes: []))
        }
        #expect(SphericalCompositor.compositorClass(for: ungraded([:])) == SphericalCompositor.self)
        #expect(SphericalCompositor.compositorClass(for: ungraded(
            [kCVImageBufferLogTransferFunctionKey: kCVImageBufferLogTransferFunction_AppleLog]
        )) == SphericalDeepCompositor.self)
        #expect(SphericalCompositor.compositorClass(for: ungraded(
            [kCVImageBufferTransferFunctionKey: kCVImageBufferTransferFunction_ITU_R_2100_HLG]
        )) == SphericalHDRCompositor.self)
        #expect(SphericalHDRCompositor.acceptsHDRSources && SphericalHDRCompositor.rendersDeep)
        #expect(!SphericalDeepCompositor.acceptsHDRSources && SphericalDeepCompositor.rendersDeep)
        #expect(!SphericalCompositor.acceptsHDRSources && !SphericalCompositor.rendersDeep)
    }

    @Test("the player composes the default reframe at 1080p")
    func previewSize() {
        #expect(SphericalComposition.previewRenderSize == CGSize(width: 1920, height: 1080))
    }

    @Test("the tracks a layout reads: its lens tracks once each, or a stitched file's first video track")
    func readTrackIDs() throws {
        let calibration = try x3()
        #expect(SphericalComposition.readTrackIDs(for: .dualFisheye(.twoTracks(lens0: 2, lens1: 1), calibration), videoTrackIDs: [1, 2]) == [2, 1])
        #expect(SphericalComposition.readTrackIDs(for: .dualFisheye(.sideBySide(trackID: 1), calibration), videoTrackIDs: [1]) == [1])
        #expect(SphericalComposition.readTrackIDs(for: .equirectangular(.full), videoTrackIDs: [3, 4]) == [3])
        #expect(SphericalComposition.readTrackIDs(for: .equirectangular(.full), videoTrackIDs: []).isEmpty)
    }
}
