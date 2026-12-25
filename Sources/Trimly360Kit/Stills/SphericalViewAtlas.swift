//
//  SphericalViewAtlas.swift
//  Trimly360Kit
//
//  Several views of one moment in one picture. Something that looks at a 360°
//  file through four directions would decode every sample time four times with a
//  reader for each — two 4K lens tracks, sought and decoded per reader, the most
//  expensive step of the chain, while the stitch itself is cheap. An atlas
//  composition decodes the lens frames once and stitches every view into its own
//  tile; the reader cuts the tiles apart again.
//
//  Tile `i` sits in row `i / columns`, column `i % columns`, rows counted from
//  the top — the order a `CGImage` is cropped in. Each tile is exactly the
//  frame a reader of that view alone renders: same size, same projection.
//

import CoreGraphics
import CoreVideo
import Foundation

/// Several views of the same moment, rendered side by side into one picture from one
/// decode.
///
/// Render it with ``SphericalFrameViews/atlas(_:)`` at ``width`` × ``height`` and
/// cut the picture apart with ``tiles(of:)``.
public nonisolated struct SphericalViewAtlas: Hashable, Sendable {
    /// The views, one per tile, in tile order.
    let views: [SphericalView]
    let tileWidth: Int
    let tileHeight: Int
    /// Tiles per row: two for the four analysis directions (a 2 × 2 square).
    let columns: Int

    /// An atlas.
    ///
    /// - Parameters:
    ///   - views: The views, one per tile.
    ///   - tileWidth: The width of a tile in pixels.
    ///   - tileHeight: The height of a tile in pixels.
    public init(views: [SphericalView], tileWidth: Int, tileHeight: Int) {
        self.views = views
        self.tileWidth = max(1, tileWidth)
        self.tileHeight = max(1, tileHeight)
        self.columns = max(1, Int(Double(views.count).squareRoot().rounded(.up)))
    }

    /// Rows of tiles.
    var rows: Int { max(1, (views.count + columns - 1) / columns) }
    /// The width of the whole picture in pixels.
    public var width: Int { columns * tileWidth }
    /// The height of the whole picture in pixels.
    public var height: Int { rows * tileHeight }

    /// Tile `index` in the atlas, origin at the top left (`CGImage.cropping`).
    func tileRect(_ index: Int) -> CGRect {
        CGRect(
            x: (index % columns) * tileWidth,
            y: (index / columns) * tileHeight,
            width: tileWidth,
            height: tileHeight
        )
    }

    /// Tile `index` in the atlas, origin at the bottom left (Core Image).
    func coreImageTileRect(_ index: Int) -> CGRect {
        let top = tileRect(index)
        return CGRect(x: top.minX, y: CGFloat(height) - top.maxY, width: top.width, height: top.height)
    }

    /// The cells of the grid no view draws, in Core Image coordinates: the
    /// last of a three-view 2 × 2, the last of a five-view 3 × 2. A render
    /// into a pooled buffer has to blank them.
    var unusedCoreImageTileRects: [CGRect] {
        (views.count..<columns * rows).map(coreImageTileRect)
    }

    /// The tiles of a rendered atlas, one per view, in the order of the views.
    ///
    /// - Returns: Nil when `image` does not have the size of the atlas, so is not a
    ///   picture of it.
    public func tiles(of image: CGImage) -> [CGImage]? {
        guard image.width == width, image.height == height else { return nil }
        var tiles: [CGImage] = []
        for index in views.indices {
            guard let tile = image.cropping(to: tileRect(index)) else { return nil }
            tiles.append(tile)
        }
        return tiles
    }
}

/// The fixed views of an atlas, each in its tile, from one decode of the lens frames.
/// The view of the composition only steadies them.
nonisolated struct SphericalAtlasTarget: SphericalFrameTarget, Hashable {
    let atlas: SphericalViewAtlas

    func draw(
        _ lenses: SphericalLensTextures, with recipe: SphericalFrameRecipe, through view: any SphericalViewSource,
        at seconds: Double, into output: CVPixelBuffer
    ) throws {
        try recipe.render(
            lenses,
            tiles: atlas.views.enumerated().map { .init(projection: .viewport($1), rect: atlas.coreImageTileRect($0)) },
            black: atlas.unusedCoreImageTileRects,
            at: seconds, motion: view.motion, into: output
        )
    }
}
