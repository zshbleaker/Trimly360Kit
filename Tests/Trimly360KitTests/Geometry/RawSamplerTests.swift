//
//  RawSamplerTests.swift
//  Trimly360KitTests
//
//  Where the samplers a `SphericalSampler` wraps look for single directions:
//  inside the half of a side-by-side frame, on the faces of a GoPro, and up to
//  the edges of a cropped picture. The fisheye pair against a real calibration:
//  `LensSamplingTests`.
//

import TrimlyMediaKitTestSupport
import Foundation
import Testing
@testable import Trimly360Kit

@Suite("Raw samplers")
struct RawSamplerTests {
    @Test("keeps the samples of a side-by-side frame half a pixel inside the half of their lens")
    func sideBySideHalfPixel() {
        let calibration = Insta360Calibration.nominalX3(frameSquare: 64)
        let sampler = FisheyePairSampler(calibration: calibration, regions: FisheyePairSampler.sideBySideRegions(),
                                         textureSizes: [TextureSize(width: 128, height: 64)])
        for j in 0..<32 {
            for i in 0..<64 {
                let direction = SphericalMath.directionForEquirect(i: i, j: j, width: 64, height: 32)
                for (lens, sample) in sampler.lensSamples(for: direction) {
                    #expect(sample.texture == 0)
                    #expect((Double(64 * lens) + 0.5 ... Double(64 * lens) + 63.5).contains(sample.x))
                    #expect((0.5...63.5).contains(sample.y))
                }
            }
        }
    }

    @Test("the regions of a side-by-side frame are its two halves, as the convenience takes them")
    func sideBySideRegions() throws {
        var calibration = try #require(Insta360Calibration.parseV3(Insta360Stub.x3OffsetV3))
        calibration.downBody = Leveling.downBodyFromAccelerometer(Insta360Stub.x3Accelerometer)
        let sampler = FisheyePairSampler(calibration: calibration, regions: FisheyePairSampler.sideBySideRegions(),
                                         textureSizes: [TextureSize(width: 256, height: 128)])
        let convenience = FisheyePairSampler.sideBySide(calibration: calibration, frameWidth: 256, frameHeight: 128)
        let a = sampler.lensSamples(for: Vec3(0, 0, 1)).map { ($0.lens, $0.sample.x.rounded(), $0.sample.y.rounded()) }
        let b = convenience.lensSamples(for: Vec3(0, 0, 1)).map { ($0.lens, $0.sample.x.rounded(), $0.sample.y.rounded()) }
        #expect(a.count == b.count && zip(a, b).allSatisfy { $0 == $1 })
    }

    @Test("reads the directions of the GoPro faces where the face table puts them")
    func eacFaces() {
        let geometry = GoProEACGeometry(trackWidth: 5888, trackHeight: 1920)
        let sampler = GoProEACSampler(geometry: geometry, viewToCamera: Mat3([1, 0, 0, 0, -1, 0, 0, 0, 1]))
        #expect(sampler.textureSizes == [TextureSize(width: 5888, height: 1920), TextureSize(width: 5888, height: 1920)])
        let forward = sampler.samples(for: SphericalMath.viewDirection(lon: 0, lat: 0))
        #expect(forward.count == 1 && forward[0].texture == 0 && forward[0].x == 2944 && forward[0].y == 960 && forward[0].weight == 1)
        let backward = sampler.samples(for: SphericalMath.viewDirection(lon: .pi, lat: 0))
        #expect(backward.count == 1 && backward[0].texture == 1)
        #expect(Approx.equal(backward[0].x, 2944, tolerance: 1e-3) && Approx.equal(backward[0].y, 960, tolerance: 1e-3))
        let up = sampler.samples(for: SphericalMath.viewDirection(lon: 0, lat: 20 * SphericalMath.degree))
        #expect(up.count == 1 && Approx.equal(up[0].y, 533.333, tolerance: 1e-3))
    }

    @Test("a picture cropped to the front half is read through its bounds, and not behind them")
    func croppedPicture() {
        let cropped = EquirectangularSampler(bounds: EquirectBounds(declaredTop: 0, bottom: 0, left: 0.25, right: 0.25), textureSize: TextureSize(width: 128, height: 128))
        let front = cropped.samples(for: Vec3(0, 0, 1))
        #expect(front.count == 1 && Approx.equal(front[0].x, 64, tolerance: 1e-9) && Approx.equal(front[0].y, 64, tolerance: 1e-9))
        #expect(cropped.samples(for: Vec3(0, 0, -1)).isEmpty, "behind the camera is outside the crop")
    }

    @Test("a cropped picture still clamps at its own edges")
    func croppedPictureStillClamps() {
        // VR180-style crop: the first column is the picture's left edge, not
        // the neighbour of the last, so nothing may wrap there.
        let sampler = EquirectangularSampler(bounds: .frontHalf, textureSize: TextureSize(width: 64, height: 8))
        let edge = SphericalMath.viewDirection(lon: -.pi / 2 + 1e-6, lat: 0)
        for sample in sampler.samples(for: edge) {
            #expect(sample.weight == 1 && sample.x == 0.5, "the crop's left edge is clamped to its first column")
        }
    }
}
