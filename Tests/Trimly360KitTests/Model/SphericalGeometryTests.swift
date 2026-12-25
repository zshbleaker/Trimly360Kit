//
//  SphericalGeometryTests.swift
//  Trimly360KitTests
//
//  A layout's rotations, mount and regions against recorded numbers, and the
//  relations between them a renderer relies on.
//

import TrimlyMediaKitTestSupport
import Foundation
import Testing
@testable import Trimly360Kit

@Suite("Spherical geometry")
struct SphericalGeometryTests {
    private static func x3() throws -> LensCalibration {
        var calibration = try #require(Insta360Calibration.parseV3(Insta360Stub.x3OffsetV3))
        calibration.downBody = Leveling.downBodyFromAccelerometer(Insta360Stub.x3Accelerometer)
        calibration.gravity = .imu
        return calibration
    }

    private static func expect(
        _ geometry: SphericalGeometry, inputs: [[Double]], mount: [Double], sourceLocation: SourceLocation = #_sourceLocation
    ) {
        #expect(geometry.viewToInputs.count == inputs.count, sourceLocation: sourceLocation)
        for (matrix, expected) in zip(geometry.viewToInputs, inputs) {
            #expect(Approx.equal(matrix.values, expected, tolerance: 1e-15), sourceLocation: sourceLocation)
        }
        #expect(Approx.equal(geometry.motionMount.values, mount, tolerance: 1e-15), sourceLocation: sourceLocation)
    }

    @Test("an X3 levelled by its accelerometer")
    func insta360() throws {
        let calibration = try Self.x3()
        for source in [DualFisheyeSource.twoTracks(lens0: 7, lens1: 3), .sideBySide(trackID: 5)] {
            Self.expect(
                SphericalLayout.dualFisheye(source, calibration).geometry,
                inputs: [
                    [-0.9973380526481955, 0.07244747780787335, -0.008256615479916088,
                     0.07291381615484704, 0.9899252248537525, -0.12137390416388898,
                     -0.0006198012928813873, -0.12165283456428559, -0.9925725181007341],
                    [0.995908034939918, -0.0898666554698383, 0.009548307534675244,
                     0.09036079737646002, 0.9885065848370046, -0.12120089946602165,
                     0.0014533546028722114, 0.12156774230258506, 0.9925820730760005],
                ],
                mount: [0.08144040428305117, 0.9892077247978562, -0.121801222286404,
                        0.9966782131411388, -0.08082997698279815, 0.009952601205069007,
                        0, -0.12220716845262856, -0.9925046135806075]
            )
        }
    }

    @Test("a tilted Osmo 360, levelled in its IMU's frame")
    func osmo360() throws {
        var calibration = try #require(DJICamdBox.parseRecords(Data(DJIOSVStub.camdRecords()))).calibration
        calibration.gravity = .imu
        calibration.downBody = Vec3(0.5, 0.1, -0.8)
        Self.expect(
            SphericalLayout.dualFisheye(.twoTracks(lens0: 1, lens1: 2), calibration).geometry,
            inputs: [
                [-0.9949052056550077, 0.0894712048179553, -0.046460039485458356,
                 0.10060301520576134, 0.8512453480824939, -0.5150343587562126,
                 -0.006531852116835967, -0.5170843846765606, -0.8559095010756608],
                [0.9913392514087581, -0.11618231435937207, 0.06122220550113988,
                 0.13110315884179932, 0.8483980853262276, -0.512867088587768,
                 0.00764528338426404, 0.5164517002052479, 0.8562821912179907],
            ],
            mount: [0, 0.5270462766947298, 0.8498365855987976,
                    -0.9922778767136677, 0.10540925533894598, -0.06537204504606133,
                    -0.12403473458920847, -0.8432740427115678, 0.5229763603684906]
        )
    }

    @Test("a GoPro: a mirrored face-table frame, a mount that is a proper rotation")
    func goPro() {
        let faceTracks = FaceTrackPair(first: 1, second: 6)
        Self.expect(
            SphericalLayout.goProEAC(GoProEACGeometry(trackWidth: 4096, trackHeight: 1344), faceTracks: faceTracks).geometry,
            inputs: [[1, 0, 0, 0, -1, 0, 0, 0, 1]], mount: [1, 0, 0, 0, 1, 0, 0, 0, 1]
        )
        let tilted = SphericalLayout.goProEAC(
            GoProEACGeometry(trackWidth: 5888, trackHeight: 1920, startDown: Vec3(0, -0.6, 0.8)), faceTracks: faceTracks
        ).geometry
        Self.expect(
            tilted,
            inputs: [[1, 0, 0, 0, -0.6, 0.8000000000000002, 0, 0.8, 0.6]],
            mount: [1, 0, 0, 0, 0.6, -0.8000000000000002, 0, 0.8, 0.6]
        )
        #expect(tilted.viewToInputs[0].determinant < 0 && tilted.motionMount.determinant > 0)
    }

    @Test("a stitched picture has no frame but the view's")
    func equirectangular() {
        let geometry = SphericalLayout.equirectangular(.frontHalf).geometry
        #expect(geometry.viewToInputs == [.identity] && geometry.motionMount == .identity)
    }

    @Test("each lens of a pair has a half of one texture, or one of its own; the others have no regions")
    func regions() throws {
        let calibration = try Self.x3()
        #expect(SphericalLayout.dualFisheye(.sideBySide(trackID: 5), calibration).geometry.regions == [
            LensRegion(texture: 0, x: 0, y: 0, width: 0.5, height: 1), LensRegion(texture: 0, x: 0.5, y: 0, width: 0.5, height: 1),
        ])
        #expect(SphericalLayout.dualFisheye(.twoTracks(lens0: 7, lens1: 3), calibration).geometry.regions == [
            LensRegion(texture: 0, x: 0, y: 0, width: 1, height: 1), LensRegion(texture: 1, x: 0, y: 0, width: 1, height: 1),
        ])
        #expect(SphericalLayout.equirectangular(.full).geometry.regions.isEmpty)
        let geometry = GoProEACGeometry(trackWidth: 4096, trackHeight: 1344)
        #expect(SphericalLayout.goProEAC(geometry, faceTracks: FaceTrackPair(first: 1, second: 6)).geometry.regions.isEmpty)
    }

    @Test("a frame rect is only of a lens there is")
    func frameRectBounds() throws {
        let calibration = try Self.x3()
        #expect(calibration.frameRect(ofLens: 1) == calibration.canvasFrame(ofLens: 1))
        #expect(calibration.frameRect(ofLens: 2) == nil)
        #expect(calibration.frameRect(ofLens: -1) == nil)
    }
}
