//
//  SphericalFrameTargetTests.swift
//  Trimly360KitTests
//
//  Where a frame is drawn, through the whole chain of a composition: the viewport
//  of a view, narrowed for a portrait, the whole sphere, and several views side by
//  side. Each has to be the pattern seen in the directions its pixels look in, and so
//  has a kind that only this file knows.
//

import AVFoundation
import CoreImage
import Foundation
import Synchronization
import Testing
@testable import Trimly360Kit

/// A kind of picture the library does not have: the view above, and what is behind the
/// viewer below it, as in a mirror.
private struct RearMirror: SphericalFrameTarget {
    func draw(
        _ lenses: SphericalLensTextures, with recipe: SphericalFrameRecipe, through view: any SphericalViewSource,
        at seconds: Double, into output: CVPixelBuffer
    ) throws {
        let width = CVPixelBufferGetWidth(output), half = CVPixelBufferGetHeight(output) / 2
        let ahead = view.view(at: seconds)
        try recipe.render(lenses, tiles: [
            .init(projection: .viewport(ahead), rect: CGRect(x: 0, y: half, width: width, height: half)),
            .init(projection: .viewport(ahead.turned(yaw: 180, pitch: 0)), rect: CGRect(x: 0, y: 0, width: width, height: half)),
        ], at: seconds, motion: view.motion, into: output)
    }
}

/// Draws nothing, and notes how wide the images were that it was given to draw from.
private final class SourceWidths: SphericalFrameTarget {
    let noted = Mutex<[Int]>([])

    func draw(
        _ lenses: SphericalLensTextures, with recipe: SphericalFrameRecipe, through view: any SphericalViewSource,
        at seconds: Double, into output: CVPixelBuffer
    ) throws {
        noted.withLock { $0 += lenses.textures.map { Int($0.extent.width) } }
        recipe.renderBlack(into: output)
    }
}

@Suite("Where a frame is drawn", .stitchesOnGPU)
struct SphericalFrameTargetTests {
    /// A movie of one frame of the pattern through two lenses, and its layout.
    private func withPattern(_ body: (AVAsset, SphericalLayout) async throws -> Void) async throws {
        let (calibration, textures) = try await PatternFrames.leveledX3LensPair()
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("spherical-target-\(UUID().uuidString).mov")
        defer { try? FileManager.default.removeItem(at: url) }
        try await SphericalPatternMovie.write(textures, frameCounts: [1, 1], to: url)
        let asset = SphericalPatternMovie.asset(at: url)
        let ids = try await asset.loadTracks(withMediaType: .video).map(\.trackID)
        try #require(ids.count == 2)
        try await body(asset, .dualFisheye(.twoTracks(lens0: ids[0], lens1: ids[1]), calibration))
    }

    private static let look = SphericalView(yawDegrees: 70, pitchDegrees: 20)

    @Test("an export writes the whole sphere, or the narrowed viewport of its view")
    func written() async throws {
        try await withPattern { asset, layout in
            let playable = try await SphericalComposition.playableAsset(from: asset, layout: layout, audio: .none)
            func frame(_ mode: SphericalExportMode, _ size: (width: Int, height: Int)) async throws -> [UInt8] {
                let spec = SphericalRenderSpec(layout: layout, defaultPath: SphericalViewPath(Self.look), exportMode: mode)
                let composition = try await SphericalComposition.videoComposition(
                    for: playable, rendering: spec, exportTimeRange: nil, renderSize: CGSize(width: size.width, height: size.height)
                ) { (configuration: try await SphericalRenderConfiguration.sourceColor($0, $1), context: ()) }.composition
                return try #require(try await SphericalPatternMovie.readFrames(playable, composition: composition).first)
            }
            let sphere = try await frame(.equirectangular(size: EquirectangularSize(width: 256)), (256, 128))
            #expect(PatternFrames.meanPatternError(sphere, width: 256, height: 128) < 5)
            let portrait = try await frame(.reframed(aspect: .portrait9x16, resolution: .hd1080), (90, 160))
            let scale = ReframedAspect.portrait9x16.viewportTangentScale
            #expect(PatternFrames.meanPatternError(portrait, width: 90, height: 160, view: Self.look, halfWidthScale: scale) < 5)
            #expect(PatternFrames.meanPatternError(portrait, width: 90, height: 160, view: Self.look) > 5, "the narrowing can be told")
        }
    }

    @Test("an atlas holds each view in its tile, and black where there is none")
    func atlas() async throws {
        try await withPattern { asset, layout in
            let views = [Self.look, .front, .back]
            let atlas = SphericalViewAtlas(views: views, tileWidth: 96, tileHeight: 96)
            let stitch = try await SphericalStillComposition.stitch(
                from: asset, spec: SphericalFrameSpec(layout: layout), context: .none, views: .atlas(atlas),
                size: CGSize(width: atlas.width, height: atlas.height), configuration: SphericalRenderConfiguration.sourceColor
            )
            let picture = try #require(try await SphericalPatternMovie.readFrames(stitch.asset, composition: stitch.composition).first)
            func tile(_ index: Int) -> [UInt8] {
                let tile = atlas.tileRect(index)
                return (Int(tile.minY)..<Int(tile.maxY)).flatMap { y -> ArraySlice<UInt8> in
                    let start = (y * atlas.width + Int(tile.minX)) * 4
                    return picture[start..<start + atlas.tileWidth * 4]
                }
            }
            for (index, view) in views.enumerated() {
                #expect(PatternFrames.meanPatternError(tile(index), width: 96, height: 96, view: view) < 5, "tile \(index)")
            }
            #expect(tile(3).enumerated().allSatisfy { $0.offset % 4 == 3 || $0.element == 0 })
        }
    }

    @Test("a kind of its own renders through a composition, without a word of it in the library")
    func ownKind() async throws {
        try await withPattern { asset, layout in
            let playable = try await SphericalComposition.playableAsset(from: asset, layout: layout, audio: .none)
            let composition = try await SphericalComposition.compose(
                playable, layout: layout, view: LiveSphericalView(Self.look), target: RearMirror(),
                supersamples: true, renderSize: CGSize(width: 128, height: 144),
                configuration: SphericalRenderConfiguration.sourceColor
            )
            let picture = try #require(try await SphericalPatternMovie.readFrames(playable, composition: composition).first)
            let half = picture.count / 2
            #expect(PatternFrames.meanPatternError(Array(picture[..<half]), width: 128, height: 72, view: Self.look) < 5)
            let behind = Self.look.turned(yaw: 180, pitch: 0)
            #expect(PatternFrames.meanPatternError(Array(picture[half...]), width: 128, height: 72, view: behind) < 5)
        }
    }

    @Test("a composition with a preview stitches large fisheye frames whole, or from halves when it is told to")
    func halvedLensFrames() async throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("spherical-large-\(UUID().uuidString).mov")
        defer { try? FileManager.default.removeItem(at: url) }
        let side = Int(SphericalFrameRecipe.largeFisheyePixels)
        try await Self.writeGreyLenses(side: side, to: url)
        let asset = SphericalPatternMovie.asset(at: url)
        let ids = try await asset.loadTracks(withMediaType: .video).map(\.trackID)
        let calibration = try await PatternFrames.leveledX3LensPair().0
        let layout = SphericalLayout.dualFisheye(.twoTracks(lens0: ids[0], lens1: ids[1]), calibration)
        let playable = try await SphericalComposition.playableAsset(from: asset, layout: layout, audio: .none)
        let frames = SphericalPreviewFrames()
        #expect(!frames.halvesLargeFisheyes, "only tvOS halves them by itself")
        func widths(with receiver: SphericalPreviewFrames?) async throws -> [Int] {
            let target = SourceWidths()
            let composition = try await SphericalComposition.compose(
                playable, layout: layout, view: LiveSphericalView(), target: target, receiver: receiver,
                supersamples: false, renderSize: CGSize(width: 64, height: 36), configuration: SphericalRenderConfiguration.sourceColor
            )
            _ = try await SphericalPatternMovie.readFrames(playable, composition: composition)
            return target.noted.withLock { $0 }
        }
        #expect(try await widths(with: frames) == [side, side])
        frames.halvesLargeFisheyes = true
        #expect(try await widths(with: frames) == [side / 2, side / 2])
        #expect(try await widths(with: nil) == [side, side], "without a preview it is a setting of nobody")
        // An immersed viewer is all round the sphere, and gets the whole of the source.
        let surface = NSObject()
        frames.attachDisplay(owner: surface, drawsWholeSphere: true, onActivity: {})
        frames.noteRenderingFailed(by: surface)
        let lens = SphericalLensFrames(seconds: 0, lenses: [], recipe: SphericalFrameRecipe(
            parameters: SphericalKernelParameters(layout: layout), configuration: .sdr()
        ))
        let sphere = frames.composedPicture(of: lens, after: nil)
        #expect(sphere.target is SphericalWholeSphereTarget && !sphere.halvesLargeFisheyes && sphere.size == nil)
        let size = RenderSize(width: 2048, height: 1024)
        #expect(frames.composedPicture(of: lens, after: size).size == size, "a size once decided is kept")
    }

    /// One grey frame for each of two lenses, in HEVC, which takes this size.
    private static func writeGreyLenses(side: Int, to url: URL) async throws {
        let attributes: [String: Any] = [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey as String: side, kCVPixelBufferHeightKey as String: side,
            kCVPixelBufferIOSurfacePropertiesKey as String: [String: Int](),
        ]
        var made: CVPixelBuffer?
        CVPixelBufferCreate(nil, side, side, kCVPixelFormatType_32BGRA, attributes as CFDictionary, &made)
        let grey = try #require(made)
        CVPixelBufferLockBaseAddress(grey, [])
        memset(CVPixelBufferGetBaseAddress(grey), 128, CVPixelBufferGetDataSize(grey))
        CVPixelBufferUnlockBaseAddress(grey, [])
        let writer = try AVAssetWriter(outputURL: url, fileType: .mov)
        let adaptors = (0..<2).map { _ in
            let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
                AVVideoCodecKey: AVVideoCodecType.hevc, AVVideoWidthKey: side, AVVideoHeightKey: side,
            ])
            writer.add(input)
            return AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: attributes)
        }
        guard writer.startWriting() else { throw writer.error ?? CocoaError(.fileWriteUnknown) }
        writer.startSession(atSourceTime: .zero)
        for adaptor in adaptors {
            while !adaptor.assetWriterInput.isReadyForMoreMediaData {
                if let error = writer.error { throw error }
                try await Task.sleep(for: .milliseconds(2))
            }
            guard adaptor.append(grey, withPresentationTime: .zero) else { throw writer.error ?? CocoaError(.fileWriteUnknown) }
            adaptor.assetWriterInput.markAsFinished()
        }
        writer.endSession(atSourceTime: CMTime(value: 1, timescale: 30))
        await writer.finishWriting()
        guard writer.status == .completed else { throw writer.error ?? CocoaError(.fileWriteUnknown) }
    }

    @Test("without a lens frame every kind of picture is black, whatever the buffer held")
    func black() throws {
        func buffer() throws -> CVPixelBuffer {
            var made: CVPixelBuffer?
            let attributes = [kCVPixelBufferIOSurfacePropertiesKey as String: [String: Int]()] as CFDictionary
            CVPixelBufferCreate(nil, 64, 64, kCVPixelFormatType_32BGRA, attributes, &made)
            let buffer = try #require(made)
            CVPixelBufferLockBaseAddress(buffer, [])
            memset(CVPixelBufferGetBaseAddress(buffer), 255, CVPixelBufferGetDataSize(buffer))
            CVPixelBufferUnlockBaseAddress(buffer, [])
            return buffer
        }
        let recipe = SphericalFrameRecipe(
            parameters: SphericalKernelParameters(layout: .equirectangular(.full)), configuration: .sdr()
        )
        let atlas = SphericalViewAtlas(views: [.front, .back], tileWidth: 32, tileHeight: 64)
        for target in [
            SphericalViewportTarget(), SphericalWholeSphereTarget(), SphericalAtlasTarget(atlas: atlas),
        ] as [any SphericalFrameTarget] {
            let output = try buffer(), name = type(of: target)
            try recipe.render([nil], on: target, through: LiveSphericalView(), at: 0, into: output)
            let pixels = SphericalPatternMovie.rgba(output)
            #expect(pixels.enumerated().allSatisfy { $0.offset % 4 == 3 || $0.element == 0 }, "\(name)")
            #expect(CVBufferCopyAttachment(output, kCVImageBufferTransferFunctionKey, nil) != nil, "\(name) has the tags of the output")
        }
    }
}
