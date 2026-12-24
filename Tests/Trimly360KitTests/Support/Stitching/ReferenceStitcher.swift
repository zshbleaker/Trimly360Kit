//
//  ReferenceStitcher.swift
//  Trimly360KitTests
//
//  The CPU stitch the GPU's is compared with: `SphericalSampler` says which
//  source pixels show a direction, this loop looks there for every output
//  pixel. It shares no code with a GPU kernel, and is far too slow for anything
//  but tests. The pixel loop and the bilinear read are ported from raw360-formats
//  `lib/src/raw_sampler.dart` (`stitchRawRgba`, MIT, see THIRD_PARTY_NOTICES.md).
//

import CoreMedia
import Foundation
import Testing
@testable import Trimly360Kit

/// Which direction each output pixel looks in: the whole sphere as an
/// equirectangular picture, or a viewport (`ViewportProjection`) turned by a `SphericalView`.
nonisolated enum SphericalDirections: Hashable, Sendable {
    case equirectangular
    /// `halfWidthScale` as in `SphericalOutputProjection.viewport`.
    case viewport(SphericalView, halfWidthScale: Double = 1)

    /// The view direction of the centre of pixel (i, j) of a `width` × `height` output.
    func direction(i: Int, j: Int, width: Int, height: Int) -> Vec3 {
        switch self {
        case .equirectangular:
            return SphericalMath.directionForEquirect(i: i, j: j, width: width, height: height)
        case let .viewport(view, halfWidthScale):
            let projection = view.projection.scalingHalfWidth(by: halfWidthScale)
            let ray = SphericalMath.viewportDirection(i: i, j: j, width: width, height: height, projection: projection)
            return view.rotation.apply(ray)
        }
    }
}

/// An RGBA image in memory, for the CPU path and the tests.
nonisolated struct RGBATexture: Sendable {
    var rgba: [UInt8]
    var width: Int
    var height: Int
}

nonisolated enum ReferenceStitcher {
    /// The RGBA pixels of a `width` × `height` picture stitched on the CPU
    /// from `textures`, the pictures of the video tracks `trackIDs` (by
    /// default those `layout` reads, lens 0 or the first face track first),
    /// bilinear as the GPU samples, opaque, black where nothing sees. The
    /// tracks are declared `trackSize` large: a GoPro's as its geometry says,
    /// the others as their textures are, unless given. A texture of another
    /// size (a frame decoded smaller) is read scaled on each axis.
    static func stitch(
        _ textures: [RGBATexture],
        layout: SphericalLayout,
        trackIDs: [CMPersistentTrackID]? = nil,
        trackSize: (width: Int, height: Int)? = nil,
        width: Int,
        height: Int,
        directions: SphericalDirections = .equirectangular
    ) -> [UInt8] {
        // A stitched picture names no track: it is the first one, whatever its id.
        let ids = trackIDs ?? (layout.lensTrackIDs.isEmpty ? [1] : layout.lensTrackIDs)
        var declared = trackSize
        if declared == nil, case let .goProEAC(geometry, _) = layout {
            declared = (geometry.trackWidth, geometry.trackHeight)
        }
        let sizes = textures.map { declared ?? (width: $0.width, height: $0.height) }
        let tracks = zip(ids, sizes).map { SphericalProbe.VideoTrack(id: $0, width: $1.width, height: $1.height) }
        var output = [UInt8](repeating: 0, count: width * height * 4)
        guard ids.count == textures.count, let sampler = SphericalSampler(layout: layout, tracks: tracks) else {
            Issue.record("\(textures.count) textures of tracks \(tracks) do not fit the layout")
            return output
        }
        let textureOfTrack = Dictionary(uniqueKeysWithValues: zip(ids, textures.indices))
        var colour = [0.0, 0.0, 0.0]
        for j in 0..<height {
            for i in 0..<width {
                colour[0] = 0; colour[1] = 0; colour[2] = 0
                for sample in sampler.samples(for: directions.direction(i: i, j: j, width: width, height: height)) {
                    let index = textureOfTrack[sample.trackID]!
                    let texture = textures[index]
                    addBilinear(
                        texture,
                        x: sample.x * Double(texture.width) / Double(sizes[index].width),
                        y: sample.y * Double(texture.height) / Double(sizes[index].height),
                        weight: sample.weight,
                        into: &colour
                    )
                }
                let at = (j * width + i) * 4
                for c in 0..<3 { output[at + c] = UInt8(min(max(colour[c].rounded(), 0), 255)) }
                output[at + 3] = 255
            }
        }
        return output
    }

    /// Adds `weight` times the colour of `texture` at (x, y) (continuous
    /// pixels, centres at half pixels) to the red, green and blue of `colour`,
    /// interpolated between the four nearest pixels, the edges clamped: GPU
    /// texture sampling with a linear filter.
    static func addBilinear(_ texture: RGBATexture, x: Double, y: Double, weight: Double, into colour: inout [Double]) {
        let tx = x - 0.5
        let ty = y - 0.5
        let x0 = Int(tx.rounded(.down))
        let y0 = Int(ty.rounded(.down))
        let fx = tx - Double(x0)
        let fy = ty - Double(y0)
        let width = texture.width, height = texture.height
        let left = min(max(x0, 0), width - 1)
        let right = min(max(x0 + 1, 0), width - 1)
        let top = min(max(y0, 0), height - 1)
        let bottom = min(max(y0 + 1, 0), height - 1)
        let rgba = texture.rgba
        for c in 0..<3 {
            let upper = Double(rgba[(top * width + left) * 4 + c]) * (1 - fx) + Double(rgba[(top * width + right) * 4 + c]) * fx
            let lower = Double(rgba[(bottom * width + left) * 4 + c]) * (1 - fx) + Double(rgba[(bottom * width + right) * 4 + c]) * fx
            colour[c] += weight * (upper * (1 - fy) + lower * fy)
        }
    }
}
