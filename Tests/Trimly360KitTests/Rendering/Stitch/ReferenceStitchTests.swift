//
//  ReferenceStitchTests.swift
//  Trimly360KitTests
//
//  The seam regression: textures drawn from a known pattern by inverse mapping,
//  stitched back by the CPU reference stitcher, must give the pattern again — and
//  a wrong lens order, a wrong lens pose or the missing radial terms must show. A
//  GPU stitch is compared with this stitcher, not with the pattern. Where single
//  directions land is tested in `RawSamplerTests` and `LensSamplingTests`. Ported
//  from raw360-formats' stitch tests (MIT, see THIRD_PARTY_NOTICES.md).
//

import TrimlyMediaKitTestSupport
import CoreMedia
import Foundation
import Testing
@testable import Trimly360Kit

@Suite("Reference stitcher")
struct ReferenceStitchTests {
    private static let side = 256

    private func x3() throws -> LensCalibration {
        var calibration = try #require(Insta360Calibration.parseV3(Insta360Stub.x3OffsetV3))
        calibration.downBody = Leveling.downBodyFromAccelerometer(Insta360Stub.x3Accelerometer)
        return calibration
    }

    /// The textures of the two lenses, lens i in texture `textureOfLens[i]`.
    private func lensTextures(_ calibration: LensCalibration, _ textureOfLens: [Int]) -> [RGBATexture] {
        let lenses = (0..<2).map { PatternFrames.lensTexture(calibration, lensIndex: $0, side: Self.side) }
        return (0..<2).map { texture in lenses[textureOfLens.firstIndex(of: texture)!] }
    }

    private func error(
        _ textures: [RGBATexture], _ layout: SphericalLayout, trackIDs: [CMPersistentTrackID]? = nil,
        trackSize: (width: Int, height: Int)? = nil, width: Int = 512, height: Int = 256
    ) -> Double {
        let stitched = ReferenceStitcher.stitch(
            textures, layout: layout, trackIDs: trackIDs, trackSize: trackSize, width: width, height: height
        )
        return PatternFrames.meanPatternError(stitched, width: width, height: height)
    }

    /// The two lenses in tracks 1 and 2, lens i in track `trackOfLens[i]`.
    private func pair(_ calibration: LensCalibration, _ trackOfLens: [CMPersistentTrackID]) -> SphericalLayout {
        .dualFisheye(.twoTracks(lens0: trackOfLens[0], lens1: trackOfLens[1]), calibration)
    }

    @Test("stitches two textures of an X3, lens 1 in texture 0, back into the pattern")
    func x3TwoTextures() throws {
        let calibration = try x3()
        let textures = lensTextures(calibration, [1, 0])
        let right = error(textures, pair(calibration, [2, 1]), trackIDs: [1, 2])
        let swapped = error(textures, pair(calibration, [1, 2]), trackIDs: [1, 2])
        #expect(right < 1)
        #expect(swapped > 10 * right, "the lenses swapped")
    }

    @Test("stitches the Kannala-Brandt lenses of an Osmo 360, placed by their quaternions")
    func osmo360() throws {
        let quaternions = try #require(DJICamdBox.parseRecords(Data(DJIOSVStub.camdRecords()))).calibration
        let angles = try #require(DJICamdBox.parseRecords(Data(DJIOSVStub.camdRecords(
            config: DJIOSVStub.config(calibration: DJIOSVStub.sampleCalibration(withQuaternion: false)))))).calibration
        let textures = lensTextures(quaternions, [0, 1])
        let right = error(textures, pair(quaternions, [1, 2]))
        let byAngles = error(textures, pair(angles, [1, 2]))
        #expect(quaternions.model == .kannalaBrandt)
        #expect(right < 1)
        #expect(byAngles > 1.5 * right, "lens 1 placed by its yaw, pitch and roll")
    }

    @Test("reads the five radial terms of a V6 string")
    func v6RadialTerms() throws {
        let v6 = try #require(Insta360Calibration.parseV6(Insta360Stub.x5OffsetV6))
        #expect(v6.lenses[0].k4 == Insta360Stub.x5K4 && v6.lenses[0].k5 == Insta360Stub.x5K5)
        // The synthetic terms of the fixture move the rim by a thousandth of a pixel at this size: terms a thousand
        // times larger move it by a few pixels, which the pattern shows
        func withTerms(_ k4: Double, _ k5: Double) -> LensCalibration {
            var calibration = v6
            for i in 0..<2 { calibration.lenses[i].k4 = k4; calibration.lenses[i].k5 = k5 }
            return calibration
        }
        let drawn = withTerms(1000 * Insta360Stub.x5K4, 1000 * Insta360Stub.x5K5)
        let textures = lensTextures(drawn, [0, 1])
        let right = error(textures, pair(drawn, [1, 2]))
        let wrong = error(textures, pair(withTerms(0, 0), [1, 2]))
        #expect(right < 1)
        #expect(wrong > 3 * right)
    }

    @Test("scales a texture decoded at another size than declared, on each axis")
    func scaledTexture() throws {
        let calibration = try x3()
        let textures = lensTextures(calibration, [1, 0])
        let declared = (width: 2 * Self.side, height: 2 * Self.side)
        #expect(error(textures, pair(calibration, [2, 1]), trackIDs: [1, 2], trackSize: declared) < 1)
    }

    @Test("the side-by-side frame of a photo stitches back into the pattern")
    func sideBySidePhoto() throws {
        let calibration = try x3()
        let frame = PatternFrames.dualFisheye(calibration, square: 128)
        #expect(error([frame], .dualFisheye(.sideBySide(trackID: 1), calibration), width: 256, height: 128) < 1.5)
    }

    @Test("stitches the two tracks of a small EAC layout back into the pattern, opaque everywhere")
    func eacStitch() {
        let geometry = GoProEACGeometry(trackWidth: 208, trackHeight: 64)
        #expect(geometry.overlap == 8 && geometry.half == 36 && geometry.middle == 72 && geometry.right == 136)
        let viewToCamera = geometry.viewToCamera
        let textures = (0..<2).map { PatternFrames.eacTrack(geometry, texture: $0, viewToCamera: viewToCamera) }
        let faceTracks = FaceTrackPair(first: 1, second: 6)
        let stitched = ReferenceStitcher.stitch(textures, layout: .goProEAC(geometry, faceTracks: faceTracks), width: 256, height: 128)
        #expect(PatternFrames.meanPatternError(stitched, width: 256, height: 128) < 1.5)
        #expect(stride(from: 3, to: stitched.count, by: 4).allSatisfy { stitched[$0] == 255 })
        // A spurious quarter turn (the former MAX-only correction): the error shows.
        var turned = geometry
        turned.startDown = Vec3(1, 0, 0)
        #expect(turned.viewToCamera == Mat3([0, 1, 0, 1, 0, 0, 0, 0, 1]))
        #expect(error(textures, .goProEAC(turned, faceTracks: faceTracks), width: 256, height: 128) > 10)
    }

    @Test("an equirectangular input is read back through its crop bounds")
    func equirectInput() {
        let full = RGBATexture(rgba: PatternFrames.equirect(width: 256, height: 128), width: 256, height: 128)
        // Every output pixel centre lands on the matching texture pixel centre: the copy is exact
        #expect(ReferenceStitcher.stitch([full], layout: .equirectangular(.full), width: 256, height: 128) == full.rgba)
        // The front half only (VR180-style crop): the texture holds longitudes -90...90 over its whole width
        let halfWidth = 128
        var half = [UInt8](repeating: 0, count: halfWidth * 128 * 4)
        for j in 0..<128 {
            for i in 0..<halfWidth {
                let lon = ((Double(i) + 0.5) / Double(halfWidth) - 0.5) * .pi
                let lat = .pi / 2 - (Double(j) + 0.5) / 128 * .pi
                let colour = PatternFrames.colour(SphericalMath.viewDirection(lon: lon, lat: lat))
                let at = (j * halfWidth + i) * 4
                for c in 0..<3 { half[at + c] = UInt8(min(max(colour[c].rounded(), 0), 255)) }
                half[at + 3] = 255
            }
        }
        let cropped = SphericalLayout.equirectangular(EquirectBounds(declaredTop: 0, bottom: 0, left: 0.25, right: 0.25))
        let stitched = ReferenceStitcher.stitch([RGBATexture(rgba: half, width: halfWidth, height: 128)], layout: cropped, width: 256, height: 128)
        // The front half matches the pattern, the back half is black
        var frontError = 0.0, backError = 0.0
        for j in 0..<128 {
            for i in 0..<256 {
                let colour = PatternFrames.colour(SphericalMath.directionForEquirect(i: i, j: j, width: 256, height: 128))
                let at = (j * 256 + i) * 4
                let e = (0..<3).reduce(0.0) { $0 + abs(Double(stitched[at + $1]) - colour[$1]) } / 3
                if (64..<192).contains(i) { frontError += e } else { backError += Double(stitched[at]) + Double(stitched[at + 1]) + Double(stitched[at + 2]) }
            }
        }
        #expect(frontError / (128 * 128) < 1.5)
        #expect(backError == 0)
    }

    @Test("a viewport render of the pattern matches the pattern seen through that view")
    func viewportRender() throws {
        let calibration = try x3()
        let textures = lensTextures(calibration, [1, 0])
        let layout = pair(calibration, [2, 1])
        for view in [SphericalView(), SphericalView(yawDegrees: 90, pitchDegrees: 20, fovDegrees: 60), SphericalView(yawDegrees: -170, pitchDegrees: -40, fovDegrees: 110)] {
            let rendered = ReferenceStitcher.stitch(textures, layout: layout, trackIDs: [1, 2], width: 160, height: 90, directions: .viewport(view))
            #expect(PatternFrames.meanPatternError(rendered, width: 160, height: 90, view: view) < 1.5, "\(view)")
        }
        // Looking right and looking straight ahead differ
        let ahead = ReferenceStitcher.stitch(textures, layout: layout, trackIDs: [1, 2], width: 64, height: 36, directions: .viewport(SphericalView()))
        let right = ReferenceStitcher.stitch(textures, layout: layout, trackIDs: [1, 2], width: 64, height: 36, directions: .viewport(.right))
        #expect(zip(ahead, right).contains { $0 != $1 })
    }

    @Test("bilinear sampling interpolates between the four nearest pixels, clamped at the edges")
    func bilinear() {
        // A 2 x 2 texture: red top-left, green top-right, blue bottom-left, white bottom-right
        let texture = RGBATexture(rgba: [255, 0, 0, 255, 0, 255, 0, 255, 0, 0, 255, 255, 255, 255, 255, 255], width: 2, height: 2)
        var colour = [0.0, 0.0, 0.0]
        ReferenceStitcher.addBilinear(texture, x: 1, y: 1, weight: 1, into: &colour)
        #expect(Approx.equal(colour, [127.5, 127.5, 127.5], tolerance: 1e-9))
        colour = [0, 0, 0]
        ReferenceStitcher.addBilinear(texture, x: 0.5, y: 0.5, weight: 0.5, into: &colour)
        #expect(Approx.equal(colour, [127.5, 0, 0], tolerance: 1e-9))
        colour = [0, 0, 0]
        ReferenceStitcher.addBilinear(texture, x: -3, y: 10, weight: 1, into: &colour)
        #expect(Approx.equal(colour, [0, 0, 255], tolerance: 1e-9), "clamped to the bottom-left pixel")
    }
}
