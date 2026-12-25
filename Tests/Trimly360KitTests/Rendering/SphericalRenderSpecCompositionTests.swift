//
//  SphericalRenderSpecCompositionTests.swift
//  Trimly360KitTests
//
//  What a composition is built with, down to its instruction. A caller who hands
//  over a `SphericalRenderSpec` has to get what one gets who takes the spec apart
//  and says every part of the render, and `.sourceColor` keeps the source's tags.
//

import TrimlyMediaKitTestSupport
import AVFoundation
import CoreImage
import Foundation
import simd
import Synchronization
import Testing
@testable import Trimly360Kit

@Suite("A composition from a render spec", .stitchesOnGPU)
struct SphericalRenderSpecCompositionTests {
    /// Everything a composition says about its frames.
    private struct Facts: Equatable {
        // The composition
        let compositor: ObjectIdentifier?
        let renderSize: CGSize
        let frameDuration: CMTime
        let timingTrack: CMPersistentTrackID
        let colorTags: [String?]
        // The instruction
        let timeRange: CMTimeRange
        let textureTracks: [CMPersistentTrackID]
        let requiredTracks: [CMPersistentTrackID]
        let timeline: LiveSphericalView<Never>.Timeline
        let draft: LiveSphericalView<Never>.Draft?
        let motion: SphericalMotionCorrection?
        let isWholeSphere: Bool
        let atlas: SphericalViewAtlas?
        let exportTimeRange: CMTimeRange?
        let hasPreview: Bool
        // How a frame is drawn
        let parameters: SphericalKernelParameters
        let tangentScale: Double
        let supersamples: Bool
        let colorProperties: [String: String]?
        let isHDR: Bool
        let rendersHalfFloat: Bool
        let outputColorSpace: CGColorSpace
        let context: ObjectIdentifier
        let hasStep: Bool

        init(_ composition: AVVideoComposition) throws {
            let instruction = try #require(composition.instructions.first as? SphericalInstruction)
            try #require(composition.instructions.count == 1)
            compositor = composition.customVideoCompositorClass.map { ObjectIdentifier($0) }
            renderSize = composition.renderSize
            frameDuration = composition.frameDuration
            timingTrack = composition.sourceTrackIDForFrameTiming
            colorTags = [composition.colorPrimaries, composition.colorTransferFunction, composition.colorYCbCrMatrix]
            timeRange = instruction.timeRange
            textureTracks = instruction.textureTrackIDs
            requiredTracks = instruction.uniqueTrackIDs
            let view = try #require(instruction.view as? LiveSphericalView<Never>)
            timeline = view.timeline
            draft = view.draft
            motion = view.motion
            isWholeSphere = instruction.target is SphericalWholeSphereTarget
            atlas = (instruction.target as? SphericalAtlasTarget)?.atlas
            tangentScale = (instruction.target as? SphericalViewportTarget)?.tangentScale ?? 1
            exportTimeRange = instruction.exportTimeRange
            hasPreview = instruction.receiver != nil
            let recipe = instruction.recipe
            parameters = recipe.parameters
            supersamples = recipe.supersamples
            colorProperties = recipe.configuration.colorProperties
            isHDR = recipe.configuration.isHDR
            rendersHalfFloat = recipe.configuration.rendersHalfFloat
            outputColorSpace = recipe.configuration.outputColorSpace
            context = ObjectIdentifier(recipe.configuration.context)
            hasStep = recipe.configuration.process != nil
        }
    }

    /// One export: what is written, and what a caller adds to it.
    private struct Export {
        let spec: SphericalRenderSpec
        var clipPath: SphericalViewPath?
        var range: CMTimeRange?
        var renderSize: CGSize?
    }

    // MARK: - Three kinds of export

    private static let path = SphericalViewPath(keys: [
        .init(time: 0, view: SphericalView(yawDegrees: -30), easesToNext: true),
        .init(time: 0.1, view: SphericalView(yawDegrees: 60, pitchDegrees: 10), easesToNext: false),
    ])

    /// A stabilized portrait of two lenses, along the path of a clip, in a range.
    private static func portrait(_ ids: [CMPersistentTrackID]) throws -> Export {
        let calibration = try #require(Insta360Calibration.parseV3(Insta360Stub.x3OffsetV3))
        let samples = (0...3).map { SphericalMotionTrack.Sample(time: Double($0) / 30, attitude: simd_quatd(angle: 0.1 * Double($0), axis: [0, 1, 0])) }
        let track = try #require(SphericalMotionTrack(samples: samples, worldDown: Vec3(0, 1, 0)))
        return Export(
            spec: SphericalRenderSpec(
                layout: .dualFisheye(.twoTracks(lens0: ids[0], lens1: ids[1]), calibration),
                defaultPath: SphericalViewPath(.right),
                exportMode: .reframed(aspect: .portrait9x16, resolution: .hd1080),
                stabilization: SphericalStabilization(stabilize: true, horizonLock: true),
                motionData: SphericalMotionData(track: track)
            ),
            clipPath: path,
            range: CMTimeRange(start: CMTime(value: 1, timescale: 30), duration: CMTime(value: 1, timescale: 30))
        )
    }

    /// The whole sphere of a GoPro recording, levelled frame by frame.
    private static func sphere(_ ids: [CMPersistentTrackID]) -> Export {
        var geometry = GoProEACGeometry(trackWidth: 208, trackHeight: 64)
        let gravity = GoProGravityTimeline(samples: [.init(time: 0, down: Vec3(0, -0.6, 0.8)), .init(time: 0.1, down: Vec3(0, -1, 0))])
        geometry.startDown = gravity.samples[0].down
        return Export(spec: SphericalRenderSpec(
            layout: .goProEAC(geometry, faceTracks: .init(first: ids[0], second: ids[1])),
            defaultPath: SphericalViewPath(.front),
            exportMode: .equirectangular(size: EquirectangularSize(width: 3840)),
            motionData: SphericalMotionData(track: nil, gravity: gravity)
        ))
    }

    /// A small still of a stitched file, through the path of the file.
    private static func still() -> Export {
        Export(
            spec: SphericalRenderSpec(
                layout: .equirectangular(.frontHalf), defaultPath: SphericalViewPath(.up), exportMode: .reframed(aspect: .square), sphereWidth: 7680
            ),
            renderSize: CGSize(width: 321, height: 180)
        )
    }

    // MARK: - Building

    /// A movie of flat colours with `count` tracks, and its track ids.
    private func withPlayable(
        tracks count: Int, colorProperties: [String: String]? = nil,
        _ body: (AVAsset, [CMPersistentTrackID]) async throws -> Void
    ) async throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("spherical-spec-\(UUID().uuidString).mov")
        defer { try? FileManager.default.removeItem(at: url) }
        let flat = RGBATexture(rgba: [UInt8](repeating: 128, count: 208 * 64 * 4), width: 208, height: 64)
        let textures = Array(repeating: flat, count: count)
        if let colorProperties {
            try await SphericalPatternMovie.write(textures, colorProperties: colorProperties, to: url)
        } else {
            try await SphericalPatternMovie.write(textures, to: url)
        }
        let asset = SphericalPatternMovie.asset(at: url)
        let ids = try await asset.loadTracks(withMediaType: .video).map(\.trackID)
        let layout = count == 1 ? SphericalLayout.equirectangular(.full)
            : .goProEAC(GoProEACGeometry(trackWidth: 208, trackHeight: 64), faceTracks: .init(first: ids[0], second: ids[1]))
        try await body(try await SphericalComposition.playableAsset(from: asset, layout: layout, audio: .none), ids)
    }

    /// The spec taken apart by the caller, as an export wrote it before the library did.
    private func byHand(
        _ export: Export, _ playable: AVAsset,
        configuration: SphericalRenderConfiguration.Provider = SphericalRenderConfiguration.sourceColor
    ) async throws -> Facts {
        let spec = export.spec
        let full = CGSize(width: spec.renderSize.width, height: spec.renderSize.height)
        let target: any SphericalFrameTarget = switch spec.exportMode {
        case .equirectangular: SphericalWholeSphereTarget()
        case .reframed: SphericalViewportTarget(tangentScale: spec.exportMode.viewportTangentScale)
        }
        return try Facts(await SphericalComposition.compose(
            playable,
            layout: spec.layout,
            view: LiveSphericalView(export.clipPath ?? spec.defaultPath, motion: spec.motion),
            target: target,
            supersamples: true,
            exportTimeRange: export.range,
            renderSize: export.renderSize ?? full,
            configuring: { (configuration: try await configuration($0, $1), context: ()) }
        ).composition)
    }

    /// The same export from its spec, with what the caller's closure was asked.
    private func fromSpec(_ export: Export, _ playable: AVAsset) async throws -> (facts: Facts, asked: Asked) {
        let calls = Mutex<[Asked]>([])
        let made = try await SphericalComposition.videoComposition(
            for: playable, rendering: export.spec, through: export.clipPath,
            exportTimeRange: export.range, renderSize: export.renderSize
        ) { track, budget in
            let asked = Asked(track: track.trackID, budget: budget)
            calls.withLock { $0.append(asked) }
            return (configuration: try await SphericalRenderConfiguration.sourceColor(track, budget), context: asked)
        }
        #expect(calls.withLock { $0 } == [made.context], "asked once, and its answer is what comes back")
        return (try Facts(made.composition), made.context)
    }

    /// What a caller is told when it is asked for a configuration.
    private struct Asked: Equatable, Sendable {
        let track: CMPersistentTrackID
        let budget: SphericalRenderBudget
    }

    /// Both ways, and the same question to the caller in both.
    private func compare(_ export: Export, _ playable: AVAsset) async throws -> Facts {
        let asked = Mutex<Asked?>(nil)
        let byHand = try await byHand(export, playable) { track, budget in
            asked.withLock { $0 = Asked(track: track.trackID, budget: budget) }
            return try await SphericalRenderConfiguration.sourceColor(track, budget)
        }
        let fromSpec = try await fromSpec(export, playable)
        #expect(fromSpec.facts == byHand)
        #expect(fromSpec.asked == asked.withLock { $0 })
        return fromSpec.facts
    }

    // MARK: - What a composition holds

    @Test("a stabilized portrait along a clip's path")
    func portrait() async throws {
        try await withPlayable(tracks: 2) { playable, ids in
            let export = try Self.portrait(ids)
            let facts = try await compare(export, playable)
            #expect(facts.renderSize == CGSize(width: 1080, height: 1920))
            #expect(facts.frameDuration == CMTime(value: 1, timescale: 30) && facts.timingTrack == ids[0])
            #expect(facts.colorTags == [
                AVVideoColorPrimaries_ITU_R_709_2, AVVideoTransferFunction_ITU_R_709_2, AVVideoYCbCrMatrix_ITU_R_709_2,
            ])
            #expect(facts.timeline.path(for: .fileDefault) == Self.path && facts.motion == export.spec.motion && facts.motion != nil)
            #expect(facts.supersamples && !facts.isWholeSphere && !facts.hasStep && !facts.hasPreview)
            #expect(facts.tangentScale == ReframedAspect.portrait9x16.viewportTangentScale)
            #expect(facts.exportTimeRange == export.range && facts.textureTracks == ids)
        }
    }

    @Test("a whole sphere, levelled by gravity")
    func sphere() async throws {
        try await withPlayable(tracks: 2) { playable, ids in
            let facts = try await compare(Self.sphere(ids), playable)
            #expect(facts.renderSize == CGSize(width: 3840, height: 1920))
            #expect(facts.isWholeSphere && facts.tangentScale == 1 && facts.motion?.mode == .gravity)
            #expect(facts.exportTimeRange == nil && facts.parameters.kind == .eac)
        }
    }

    @Test("a still at a size of its own")
    func still() async throws {
        try await withPlayable(tracks: 1) { playable, ids in
            let facts = try await compare(Self.still(), playable)
            #expect(facts.renderSize == CGSize(width: 322, height: 180))
            #expect(facts.timeline.path(for: .fileDefault) == SphericalViewPath(.up) && facts.motion == nil)
            #expect(facts.textureTracks == ids && facts.parameters.kind == .equirectangular)
        }
    }

    @Test("the frames are the same, byte for byte")
    func pixels() async throws {
        try await withPlayable(tracks: 2) { playable, ids in
            let spec = try Self.portrait(ids).spec, size = CGSize(width: 90, height: 160)
            let byHand = try await SphericalComposition.compose(
                playable, layout: spec.layout, view: LiveSphericalView(spec.defaultPath, motion: spec.motion),
                target: SphericalViewportTarget(tangentScale: spec.exportMode.viewportTangentScale),
                supersamples: true, renderSize: size, configuration: SphericalRenderConfiguration.sourceColor
            )
            let fromSpec = try await SphericalComposition.videoComposition(
                for: playable, rendering: spec, exportTimeRange: nil, renderSize: size
            ) { (configuration: try await SphericalRenderConfiguration.sourceColor($0, $1), context: ()) }.composition
            let expected = try await SphericalPatternMovie.readFrames(playable, composition: byHand)
            #expect(expected.count == 3 && expected[0].contains { $0 > 20 && $0 < 250 })
            #expect(try await SphericalPatternMovie.readFrames(playable, composition: fromSpec) == expected)
        }
    }

    // MARK: - The colour of the source

    @Test("the colour of the source keeps its tags, for SDR, HLG and PQ", arguments: [
        [AVVideoColorPrimaries_P3_D65, AVVideoTransferFunction_ITU_R_709_2, AVVideoYCbCrMatrix_ITU_R_709_2],
        [AVVideoColorPrimaries_ITU_R_2020, AVVideoTransferFunction_ITU_R_2100_HLG, AVVideoYCbCrMatrix_ITU_R_2020],
        [AVVideoColorPrimaries_ITU_R_2020, AVVideoTransferFunction_SMPTE_ST_2084_PQ, AVVideoYCbCrMatrix_ITU_R_2020],
    ])
    func sourceColor(_ tags: [String]) async throws {
        let properties = [AVVideoColorPrimariesKey: tags[0], AVVideoTransferFunctionKey: tags[1], AVVideoYCbCrMatrixKey: tags[2]]
        try await withPlayable(tracks: 1, colorProperties: properties) { playable, _ in
            let facts = try await compare(Self.still(), playable)
            #expect(facts.colorTags == tags && facts.isHDR == (tags[1] != AVVideoTransferFunction_ITU_R_709_2))
        }
    }

    @Test("what the caller throws comes through")
    func thrown() async throws {
        struct Refused: Error {}
        try await withPlayable(tracks: 1) { playable, _ in
            await #expect(throws: Refused.self) {
                _ = try await SphericalComposition.videoComposition(
                    for: playable, rendering: Self.still().spec, exportTimeRange: nil
                ) { _, _ -> (configuration: SphericalRenderConfiguration, context: Int) in throw Refused() }
            }
        }
    }
}
