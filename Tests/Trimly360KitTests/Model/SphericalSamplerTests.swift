//
//  SphericalSamplerTests.swift
//  Trimly360KitTests
//
//  `SphericalSampler` says what the samplers it wraps say, by track: for every
//  layout, whatever the ids and the order of the tracks, and not at all for
//  tracks the layout cannot be of.
//

import TrimlyMediaKitTestSupport
import CoreMedia
import Foundation
import Testing
@testable import Trimly360Kit

@Suite("Spherical sampler")
struct SphericalSamplerTests {
    private typealias Track = SphericalVideoTrack

    private func x3() throws -> LensCalibration {
        var calibration = try #require(Insta360Calibration.parseV3(Insta360Stub.x3OffsetV3))
        calibration.downBody = Leveling.downBodyFromAccelerometer(Insta360Stub.x3Accelerometer)
        return calibration
    }

    /// `layout` over `tracks` gives, everywhere, exactly the samples of `raw`
    /// with its textures named by `trackIDs`; returns the most of one direction.
    private func expectSame(
        _ layout: SphericalLayout, _ tracks: [Track], _ raw: some RawSampler, _ trackIDs: [CMPersistentTrackID],
        sourceLocation: SourceLocation = #_sourceLocation
    ) throws -> Int {
        let sampler = try #require(SphericalSampler(layout: layout, tracks: tracks), sourceLocation: sourceLocation)
        var most = 0
        var equal = true
        for j in 0..<45 {
            for i in 0..<90 {
                let direction = SphericalMath.directionForEquirect(i: i, j: j, width: 90, height: 45)
                let expected = raw.samples(for: direction)
                let samples = sampler.samples(for: direction)
                most = max(most, samples.count)
                equal = equal && samples.count == expected.count && zip(samples, expected).allSatisfy {
                    $0.trackID == trackIDs[$1.texture] && $0.x == $1.x && $0.y == $1.y && $0.weight == $1.weight
                }
                if !samples.isEmpty, !Approx.equal(samples.reduce(0) { $0 + $1.weight }, 1, tolerance: 1e-12) { equal = false }
            }
        }
        #expect(equal, sourceLocation: sourceLocation)
        return most
    }

    @Test("two lenses in two tracks, lens 1 in the first, ids far apart")
    func twoTracks() throws {
        for calibration in [try x3(), DJICamdBox.nominalOsmo360()] {
            let raw = FisheyePairSampler(
                calibration: calibration, regions: FisheyePairSampler.wholeTextureRegions([0, 1]),
                textureSizes: [TextureSize(width: 3840, height: 3840), TextureSize(width: 3840, height: 3840)]
            )
            let tracks = [Track(id: 3, width: 3840, height: 3840), Track(id: 9, width: 640, height: 480), Track(id: 41, width: 3840, height: 3840)]
            let most = try expectSame(.dualFisheye(.twoTracks(lens0: 41, lens1: 3), calibration), tracks, raw, [41, 3])
            #expect(most == 2, "the lenses overlap")
        }
    }

    @Test("two lenses side by side in one track: two places of it at the seam")
    func sideBySide() throws {
        let calibration = try x3()
        let raw = FisheyePairSampler.sideBySide(calibration: calibration, frameWidth: 5760, frameHeight: 2880)
        let layout = SphericalLayout.dualFisheye(.sideBySide(trackID: 7), calibration)
        let tracks = [Track(id: 7, width: 5760, height: 2880)]
        #expect(try expectSame(layout, tracks, raw, [7]) == 2)
        let seam = try #require(SphericalSampler(layout: layout, tracks: tracks)).samples(for: Vec3(1, 0, 0))
        #expect(seam.map(\.trackID) == [7, 7])
        #expect(seam.count == 2 && seam[0].x < 2880 && seam[1].x > 2880)
    }

    @Test("the faces of a GoPro, levelled by its start, their tracks not neighbours")
    func goPro() throws {
        let geometry = GoProEACGeometry(trackWidth: 4096, trackHeight: 1344, startDown: Vec3(0, -0.6, 0.8))
        let layout = SphericalLayout.goProEAC(geometry, faceTracks: FaceTrackPair(first: 1, second: 6))
        let tracks = [Track(id: 1, width: 4096, height: 1344), Track(id: 6, width: 4096, height: 1344)]
        #expect(try expectSame(layout, tracks, GoProEACSampler(geometry: geometry), [1, 6]) == 2, "split faces overlap")
    }

    @Test("a stitched picture is the first track, whatever its id; outside its bounds nothing is seen")
    func equirectangular() throws {
        for bounds in [EquirectBounds.full, .frontHalf, EquirectBounds(declaredTop: 0.1, bottom: 0.2, left: 0.05, right: 0)] {
            let raw = EquirectangularSampler(bounds: bounds, textureSize: TextureSize(width: 7680, height: 3840))
            let tracks = [Track(id: 12, width: 7680, height: 3840), Track(id: 1, width: 1920, height: 1080)]
            _ = try expectSame(.equirectangular(bounds), tracks, raw, [12])
        }
        let half = try #require(SphericalSampler(layout: .equirectangular(.frontHalf), tracks: [Track(id: 1, width: 3840, height: 3840)]))
        #expect(half.samples(for: Vec3(0, 0, -1)).isEmpty)
    }

    @Test("a missing track or a size the layout cannot have gives no sampler")
    func mismatches() throws {
        func sampler(_ layout: SphericalLayout, _ tracks: Track...) -> SphericalSampler? {
            SphericalSampler(layout: layout, tracks: tracks)
        }
        let calibration = try x3()
        let two = SphericalLayout.dualFisheye(.twoTracks(lens0: 2, lens1: 1), calibration)
        #expect(sampler(two, Track(id: 1, width: 3840, height: 3840), Track(id: 2, width: 3840, height: 3840)) != nil)
        #expect(sampler(two, Track(id: 1, width: 3840, height: 3840)) == nil, "lens 0's track is missing")
        #expect(sampler(two, Track(id: 1, width: 3840, height: 3840), Track(id: 2, width: 2880, height: 2880)) == nil)
        #expect(sampler(two, Track(id: 1, width: 3840, height: 2160), Track(id: 2, width: 3840, height: 2160)) == nil)
        #expect(sampler(two, Track(id: 1, width: 0, height: 0), Track(id: 2, width: 0, height: 0)) == nil)

        let side = SphericalLayout.dualFisheye(.sideBySide(trackID: 1), calibration)
        #expect(sampler(side, Track(id: 1, width: 5760, height: 2880)) != nil)
        #expect(sampler(side, Track(id: 1, width: 3840, height: 3840)) == nil, "one lens, not two")
        #expect(sampler(side, Track(id: 4, width: 5760, height: 2880)) == nil)

        let goPro = SphericalLayout.goProEAC(GoProEACGeometry(trackWidth: 4096, trackHeight: 1344), faceTracks: FaceTrackPair(first: 1, second: 6))
        #expect(sampler(goPro, Track(id: 1, width: 4096, height: 1344)) == nil)
        #expect(sampler(goPro, Track(id: 1, width: 4096, height: 1344), Track(id: 6, width: 5888, height: 1920)) == nil)

        #expect(sampler(.equirectangular(.full)) == nil)
        #expect(sampler(.equirectangular(.full), Track(id: 1, width: 0, height: 1920)) == nil)
    }
}
