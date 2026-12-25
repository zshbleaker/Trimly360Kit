//
//  SphericalKernelParametersTests.swift
//  Trimly360KitTests
//
//  The CPU half of the GPU stitch: which kernel a layout runs, which tracks
//  feed it, and that the user's view is multiplied on the right of the
//  layout's rotations (`viewToLens_i · R_view`).
//

import TrimlyMediaKitTestSupport
import Foundation
import Testing
@testable import Trimly360Kit

@Suite("Spherical kernel parameters")
struct SphericalKernelParametersTests {
    private func x3() throws -> LensCalibration {
        try #require(Insta360Calibration.parseV3(Insta360Stub.x3OffsetV3))
    }

    @Test("each layout picks its kernel and its textures")
    func kernelsAndTextures() throws {
        let calibration = try x3()
        let twoTracks = SphericalKernelParameters(layout: .dualFisheye(.twoTracks(lens0: 2, lens1: 1), calibration))
        #expect(twoTracks.kind == .fisheye && twoTracks.textureTrackIDs == [2, 1])
        let sideBySide = SphericalKernelParameters(layout: .dualFisheye(.sideBySide(trackID: 3), calibration))
        #expect(sideBySide.kind == .fisheye && sideBySide.textureTrackIDs == [3, 3])
        let geometry = GoProEACGeometry(trackWidth: 4096, trackHeight: 1344)
        let eac = SphericalKernelParameters(layout: .goProEAC(geometry, faceTracks: FaceTrackPair(first: 1, second: 6)))
        #expect(eac.kind == .eac && eac.textureTrackIDs == [1, 6])
        let equirect = SphericalKernelParameters(layout: .equirectangular(.full))
        #expect(equirect.kind == .equirectangular && equirect.textureTrackIDs == [nil])
    }

    @Test("the argument lists match the kernels' signatures")
    func argumentCounts() throws {
        let calibration = try x3()
        let fisheye = SphericalKernelParameters(layout: .dualFisheye(.twoTracks(lens0: 1, lens1: 2), calibration))
        // output and its shape, shared, then 3 rows + 5 vectors per lens
        #expect(fisheye.arguments(.equirectangular, width: 4, height: 2).count == 3 + 2 * 8)
        let geometry = GoProEACGeometry(trackWidth: 208, trackHeight: 64)
        let eac = SphericalKernelParameters(layout: .goProEAC(geometry, faceTracks: FaceTrackPair(first: 1, second: 2)))
        #expect(eac.arguments(.equirectangular, width: 4, height: 2).count == 2 + 3 + 2)
        #expect(SphericalKernelParameters(layout: .equirectangular(.full)).arguments(.equirectangular, width: 4, height: 2).count == 2 + 3 + 1)
    }

    @Test("the view turns every lens: layout rotation times the view rotation")
    func viewMultipliesOnTheRight() throws {
        let calibration = try x3()
        let parameters = SphericalKernelParameters(layout: .dualFisheye(.twoTracks(lens0: 1, lens1: 2), calibration))
        let view = SphericalView(yawDegrees: 30, pitchDegrees: -10, fovDegrees: 70)
        let rotations = parameters.rotations(for: .viewport(view))
        let expected = LensProjection.viewToLens(calibration).map { $0 * view.rotation }
        #expect(zip(rotations, expected).allSatisfy { Approx.equal($0, $1, tolerance: 1e-12) })
        // A whole sphere has no view
        #expect(parameters.rotations(for: .equirectangular) == LensProjection.viewToLens(calibration))
    }

    @Test("GoPro horizontal drags pan across front-face columns while the horizon stays level",
          arguments: [1344, 1920])
    func goProHorizontalDrag(face: Int) throws {
        let geometry = GoProEACGeometry(trackWidth: 3 * face + 64, trackHeight: face)
        let layout = try #require(SphericalProbe.goProLayout(videoTracks: [
            .init(id: 1, width: geometry.trackWidth, height: face),
            .init(id: 6, width: geometry.trackWidth, height: face),
        ]))
        let parameters = SphericalKernelParameters(layout: layout)
        for dx in [-150.0, 0, 150] {
            let view = SphericalView.front.dragged(dx: dx, dy: 0, viewportWidth: 900)
            let rotation = try #require(parameters.rotations(for: .viewport(view)).first)
            let centre = rotation.apply(Vec3(0, 0, 1))
            let sample = try #require(geometry.samples(viewToCamera: .identity, direction: centre).first)
            // A level camera's front EAC face has up along its rows. Turning
            // horizontally changes columns, never the horizon's row or roll.
            let expectedX = Double(geometry.middle) + Double(face) * (0.5 + view.yawDegrees / 90)
            #expect(sample.texture == 0)
            #expect(Approx.equal(sample.x, expectedX, tolerance: 1e-9))
            #expect(Approx.equal(sample.y, Double(face) / 2, tolerance: 1e-9))
            #expect(Approx.equal(rotation.apply(Vec3(0, -1, 0)), Vec3(0, 1, 0), tolerance: 1e-9))
        }
    }

    @Test("the output arguments carry the size, the projection (−1 for a whole sphere, else ξ), the half width, then the sphericity")
    func output() {
        #expect(
            SphericalKernelParameters.outputArguments(.equirectangular, width: 7680, height: 3840)
                == [.vector([7680, 3840, -1, 0]), .scalar(1)]
        )
        // Wide enough that the surface is neither the cylinder nor the sphere
        let fisheye = SphericalView(fovDegrees: 250)
        #expect(fisheye.projection.sphericity > 0.3 && fisheye.projection.sphericity < 0.7)
        #expect(
            SphericalKernelParameters.outputArguments(.viewport(fisheye), width: 1920, height: 1080)
                == [.vector([1920, 1080, fisheye.projection.xi, fisheye.projection.halfWidth]), .scalar(fisheye.projection.sphericity)]
        )
        let pinhole = SphericalKernelParameters.outputArguments(.viewport(SphericalView(fovDegrees: 90)), width: 1920, height: 1080)
        guard pinhole.count == 2, case let .vector(values) = pinhole[0] else {
            Issue.record("not a vector and a scalar")
            return
        }
        #expect(values[0] == 1920 && values[1] == 1080 && values[2] == 0)
        #expect(Approx.equal(values[3], 1, tolerance: 1e-12))
    }

    @Test("an equidistant lens's radius goes in the focal length's slot")
    func equidistantRadius() throws {
        let calibration = try #require(Insta360Calibration.parseV1(Insta360Stub.x3OffsetV1))
        let parameters = SphericalKernelParameters(layout: .dualFisheye(.twoTracks(lens0: 1, lens1: 2), calibration))
        let arguments = parameters.arguments(.equirectangular, width: 4, height: 2)
        // output and its shape, shared, 3 rows, then lens 0's (cx, cy, radius, fy)
        guard case let .vector(intrinsics) = arguments[6] else {
            Issue.record("not a vector")
            return
        }
        #expect(intrinsics[2] == calibration.lenses[0].radius)
        guard case let .vector(shared) = arguments[2] else {
            Issue.record("not a vector")
            return
        }
        #expect(shared == [1, calibration.maxTheta, calibration.blendStart, calibration.blendEnd])
    }
}
