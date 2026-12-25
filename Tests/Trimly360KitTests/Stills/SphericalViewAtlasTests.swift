//
//  SphericalViewAtlasTests.swift
//  Trimly360KitTests
//
//  Several directions of a 360° moment are stitched into one atlas from one
//  decode, and cut apart again. The tile arithmetic is pure; the cut is checked on
//  a synthetic picture.
//

import CoreGraphics
import CoreImage
import CoreVideo
import Foundation
import Testing
@testable import Trimly360Kit

@Suite("Spherical view atlas")
struct SphericalViewAtlasTests {
    private static let four = SphericalView.analysisDirections

    @Test("four views make a 2 × 2 atlas, tile i in row i / 2, column i % 2 from the top left")
    func fourViewsTwoByTwo() {
        let atlas = SphericalViewAtlas(views: Self.four, tileWidth: 300, tileHeight: 200)
        #expect(atlas.columns == 2 && atlas.rows == 2)
        #expect(atlas.width == 600 && atlas.height == 400)
        #expect(atlas.tileRect(0) == CGRect(x: 0, y: 0, width: 300, height: 200))
        #expect(atlas.tileRect(1) == CGRect(x: 300, y: 0, width: 300, height: 200))
        #expect(atlas.tileRect(2) == CGRect(x: 0, y: 200, width: 300, height: 200))
        #expect(atlas.tileRect(3) == CGRect(x: 300, y: 200, width: 300, height: 200))
    }

    @Test("Core Image's tile rects are the same tiles counted from the bottom")
    func coreImageRects() {
        let atlas = SphericalViewAtlas(views: Self.four, tileWidth: 300, tileHeight: 200)
        #expect(atlas.coreImageTileRect(0) == CGRect(x: 0, y: 200, width: 300, height: 200))
        #expect(atlas.coreImageTileRect(1) == CGRect(x: 300, y: 200, width: 300, height: 200))
        #expect(atlas.coreImageTileRect(2) == CGRect(x: 0, y: 0, width: 300, height: 200))
        #expect(atlas.coreImageTileRect(3) == CGRect(x: 300, y: 0, width: 300, height: 200))
    }

    @Test("one view is a one-tile atlas; three views leave the last cell empty")
    func otherCounts() {
        let one = SphericalViewAtlas(views: [.front], tileWidth: 64, tileHeight: 64)
        #expect(one.columns == 1 && one.rows == 1 && one.width == 64 && one.height == 64)
        let three = SphericalViewAtlas(views: Array(Self.four.prefix(3)), tileWidth: 64, tileHeight: 64)
        #expect(three.columns == 2 && three.rows == 2)
        #expect(three.tileRect(2) == CGRect(x: 0, y: 64, width: 64, height: 64))
    }

    /// A picture whose quadrants are flat red, green, blue and white, top left first.
    private func quadrants(width: Int, height: Int) throws -> CGImage {
        let context = try #require(CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ))
        let colours: [(CGFloat, CGFloat, CGFloat)] = [(1, 0, 0), (0, 1, 0), (0, 0, 1), (1, 1, 1)]
        for (index, colour) in colours.enumerated() {
            context.setFillColor(red: colour.0, green: colour.1, blue: colour.2, alpha: 1)
            // CGContext's origin is the bottom left: the top row is the upper half.
            let x = (index % 2) * width / 2
            let y = index < 2 ? height / 2 : 0
            context.fill(CGRect(x: x, y: y, width: width / 2, height: height / 2))
        }
        return try #require(context.makeImage())
    }

    private func centreColour(_ image: CGImage) throws -> [UInt8] {
        var pixel = [UInt8](repeating: 0, count: 4)
        let context = try #require(CGContext(
            data: &pixel, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ))
        context.interpolationQuality = .none
        context.draw(image, in: CGRect(x: -image.width / 2, y: -image.height / 2, width: image.width, height: image.height))
        return Array(pixel.prefix(3))
    }

    @Test("the tiles of a rendered atlas come out in view order, each its tile's size")
    func tilesInViewOrder() throws {
        let atlas = SphericalViewAtlas(views: Self.four, tileWidth: 40, tileHeight: 30)
        let tiles = try #require(atlas.tiles(of: try quadrants(width: 80, height: 60)))
        #expect(tiles.count == 4)
        #expect(tiles.allSatisfy { $0.width == 40 && $0.height == 30 })
        #expect(try tiles.map(centreColour) == [[255, 0, 0], [0, 255, 0], [0, 0, 255], [255, 255, 255]])
    }

    @Test("a picture that is not the atlas (a stitch that fell back to the lens track) has no tiles")
    func wrongSizeHasNoTiles() throws {
        let atlas = SphericalViewAtlas(views: Self.four, tileWidth: 40, tileHeight: 30)
        #expect(atlas.tiles(of: try quadrants(width: 40, height: 30)) == nil)
    }

    // MARK: - Cells no view draws

    @Test("a square count has no unused cell; three views leave one, five leave one of a 3 × 2 grid")
    func unusedCells() {
        #expect(SphericalViewAtlas(views: Self.four, tileWidth: 64, tileHeight: 32).unusedCoreImageTileRects.isEmpty)
        let three = SphericalViewAtlas(views: Array(Self.four.prefix(3)), tileWidth: 64, tileHeight: 32)
        // Tile 3 is the bottom right: Core Image counts from the bottom.
        #expect(three.unusedCoreImageTileRects == [CGRect(x: 64, y: 0, width: 64, height: 32)])
        let five = SphericalViewAtlas(views: Self.four + [.front], tileWidth: 64, tileHeight: 32)
        #expect(five.columns == 3 && five.rows == 2)
        #expect(five.unusedCoreImageTileRects == [CGRect(x: 128, y: 0, width: 64, height: 32)])
        let two = SphericalViewAtlas(views: Array(Self.four.prefix(2)), tileWidth: 64, tileHeight: 32)
        #expect(two.columns == 2 && two.rows == 1 && two.unusedCoreImageTileRects.isEmpty)
    }

    @Test("a render into a buffer left dirty by the pool leaves the unused cell black, not the old frame", .stitchesOnGPU)
    func renderClearsUnusedCells() throws {
        let atlas = SphericalViewAtlas(views: Array(Self.four.prefix(3)), tileWidth: 32, tileHeight: 16)
        func buffer(_ width: Int, _ height: Int, fill: UInt8) throws -> CVPixelBuffer {
            var made: CVPixelBuffer?
            let attributes = [kCVPixelBufferIOSurfacePropertiesKey as String: [String: Int]()] as CFDictionary
            CVPixelBufferCreate(nil, width, height, kCVPixelFormatType_32BGRA, attributes, &made)
            let pixels = try #require(made)
            CVPixelBufferLockBaseAddress(pixels, [])
            defer { CVPixelBufferUnlockBaseAddress(pixels, []) }
            let base = try #require(CVPixelBufferGetBaseAddress(pixels)).assumingMemoryBound(to: UInt8.self)
            let rowBytes = CVPixelBufferGetBytesPerRow(pixels)
            for y in 0..<height { for x in 0..<width * 4 { base[y * rowBytes + x] = fill } }
            return pixels
        }
        let lens = try buffer(128, 64, fill: 200)
        let output = try buffer(atlas.width, atlas.height, fill: 255)
        let recipe = SphericalFrameRecipe(
            parameters: SphericalKernelParameters(layout: .equirectangular(.full)),
            configuration: .sdr(context: CIContext(options: [.workingColorSpace: NSNull(), .outputColorSpace: NSNull()]))
        )
        try recipe.render([lens], on: SphericalAtlasTarget(atlas: atlas), through: LiveSphericalView(), at: 0, into: output)

        CVPixelBufferLockBaseAddress(output, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(output, .readOnly) }
        let base = try #require(CVPixelBufferGetBaseAddress(output)).assumingMemoryBound(to: UInt8.self)
        let rowBytes = CVPixelBufferGetBytesPerRow(output)
        // Tile 3 is the bottom-right cell in image rows (origin at the top).
        let cell = atlas.tileRect(3)
        var brightest: UInt8 = 0
        for y in Int(cell.minY)..<Int(cell.maxY) {
            for x in Int(cell.minX)..<Int(cell.maxX) {
                let at = y * rowBytes + x * 4
                brightest = max(brightest, base[at], base[at + 1], base[at + 2])
            }
        }
        #expect(brightest == 0, "the cell no view draws holds the pool's previous pixels: \(brightest)")
    }
}
