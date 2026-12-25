//
//  SphericalFrameTargetTests.swift
//  Trimly360KitTests
//
//  Where a frame is drawn, through the whole chain of a composition: the viewport
//  of a view, narrowed for a portrait, the whole sphere, and several views side by
//  side. Each has to be the pattern seen in the directions its pixels look in.
//

import AVFoundation
import CoreImage
import Foundation
import Testing
@testable import Trimly360Kit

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
            parameters: SphericalKernelParameters(layout: .equirectangular(.full)), viewportTangentScale: 1, configuration: .sdr()
        )
        let atlas = SphericalViewAtlas(views: [.front, .back], tileWidth: 32, tileHeight: 64)
        for (name, draw) in [
            ("viewport", { try recipe.render([nil], through: .viewport(.front), at: 0, into: $0) }),
            ("sphere", { try recipe.render([nil], through: .equirectangular, at: 0, into: $0) }),
            ("atlas", { try recipe.render([nil], atlas: atlas, at: 0, into: $0) }),
        ] as [(String, (CVPixelBuffer) throws -> Void)] {
            let output = try buffer()
            try draw(output)
            let pixels = SphericalPatternMovie.rgba(output)
            #expect(pixels.enumerated().allSatisfy { $0.offset % 4 == 3 || $0.element == 0 }, "\(name)")
            #expect(CVBufferCopyAttachment(output, kCVImageBufferTransferFunctionKey, nil) != nil, "\(name) has the tags of the output")
        }
    }
}
