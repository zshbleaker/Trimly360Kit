//
//  SphericalImmersiveCanvas.swift
//  Trimly360Kit
//
//  The equirectangular picture an immersed viewer stands in: how many pixels
//  it is worth drawing, and the sphere it is shown on.
//
//  The whole sphere is drawn once per video frame, not per display refresh,
//  so its cost is against the source's frame interval. It opens at the
//  source's own resolution, capped at 5760 × 2880 (66 MB a picture, 127 MB in
//  half-float), and gives up a step of that when draws keep taking most of a
//  frame: a steady picture matters more here than a sharp one.
//
//  A sphere the compositor has to stitch itself (no budget for the lens
//  frames, a broken premise) is smaller: AVPlayer keeps its whole look-ahead
//  of them (`composed`).
//
//  Pure: Foundation only.
//

import Foundation

nonisolated struct SphericalImmersiveCanvas: Hashable, Sendable {
    struct Size: Hashable, Sendable {
        let width: Int
        let height: Int
    }

    private static let widths = [5760, 4608, 3840, 3072, 2560, 2048]
    private static let unknownWidth = 3840
    /// The widest sphere the compositor stitches ahead of the display.
    private static let composedWidth = 3840
    /// Share of the frame interval a draw may take.
    private static let budget = 0.8
    /// Slow draws, net of quick ones, before the size is given up.
    static let patience = 24

    private var width: Int
    private var slow = 0

    var size: Size { Size(width: width, height: width / 2) }

    /// `sourcePixelsPerRadian` at the source's densest
    /// (`SphericalKernelParameters.sourcePixelsPerRadian`).
    init(sourcePixelsPerRadian: Double) {
        let wanted = sourcePixelsPerRadian * 2 * .pi
        width = wanted.isFinite && wanted > 0
            ? Self.widths.last { Double($0) >= wanted } ?? Self.widths[0]
            : Self.unknownWidth
    }

    /// The sphere the compositor stitches when no lens frames wait for the
    /// surface: no larger than the source resolves or 3840 × 1920, and one
    /// whose look-ahead fits `memoryCeiling` (`SphericalPreviewBudget`). The
    /// smallest takes no more than the window's 1080p picture would, so it
    /// needs no room of its own.
    static func composed(
        sourcePixelsPerRadian: Double, bytesPerPixel: Int, frameInterval: Double?, memoryCeiling: Int
    ) -> Size {
        let largest = min(SphericalImmersiveCanvas(sourcePixelsPerRadian: sourcePixelsPerRadian).width, composedWidth)
        let width = widths.first { width in
            width <= largest && SphericalPreviewBudget.make(
                frameCost: width * width / 2 * bytesPerPixel, frameInterval: frameInterval, ceiling: memoryCeiling
            ) != nil
        } ?? widths[widths.count - 1]
        return Size(width: width, height: width / 2)
    }

    /// A draw of a playing frame took `seconds`. True when the size changed.
    /// `frameInterval` nil: paused, there is nothing to keep up with.
    mutating func noteDraw(seconds: Double, frameInterval: Double?) -> Bool {
        guard let frameInterval, frameInterval > 0, seconds.isFinite else { return false }
        slow = seconds > frameInterval * Self.budget ? slow + 1 : max(0, slow - 1)
        guard slow >= Self.patience, let smaller = Self.widths.first(where: { $0 < width }) else { return false }
        slow = 0
        width = smaller
        return true
    }
}

/// A unit sphere seen from inside, carrying an equirectangular picture whose
/// middle is straight ahead (−z), for a RealityKit mesh. Texture v runs up,
/// RealityKit's way.
public nonisolated struct SphericalImmersiveMesh: Sendable {
    /// The vertices, on the unit sphere: x right, y up, −z ahead.
    public private(set) var positions: [SIMD3<Float>] = []
    /// The texture coordinate of each vertex.
    public private(set) var textureCoordinates: [SIMD2<Float>] = []
    /// Three vertices for each triangle, facing inwards.
    public private(set) var indices: [UInt32] = []

    /// A sphere of `columns` steps of longitude and `rows` of latitude.
    public init(columns: Int = 192, rows: Int = 96) {
        let look = SphericalImmersiveLook(facing: .front)
        for row in 0...rows {
            let v = Double(row) / Double(rows)
            for column in 0...columns {
                let u = Double(column) / Double(columns)
                positions.append(SIMD3<Float>(look.direction(ofContentAt: (u * 2 - 1) * .pi, latitude: (0.5 - v) * .pi)))
                textureCoordinates.append(SIMD2(Float(u), Float(1 - v)))
            }
        }
        let stride = UInt32(columns + 1)
        for row in 0..<UInt32(rows) {
            for column in 0..<UInt32(columns) {
                let upperLeft = row * stride + column
                let lowerLeft = upperLeft + stride
                indices += [upperLeft, lowerLeft, upperLeft + 1, upperLeft + 1, lowerLeft, lowerLeft + 1]
            }
        }
    }
}
