//
//  SphericalImmersiveMesh.swift
//  Trimly360Kit
//
//  The sphere an immersed viewer's picture is shown on.
//
//  Pure: Foundation only.
//

import Foundation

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
