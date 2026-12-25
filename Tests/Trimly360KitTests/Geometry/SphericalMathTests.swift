//
//  SphericalMathTests.swift
//  Trimly360KitTests
//
//  The frames, rotations, lens models and blending of the library against the numbers raw360-formats documents (docs/stitching-math.md): the
//  mirrored roll table, the X3 pose, the Osmo 360 radii of OSVplat's bundle
//  adjustment, the levelled body frame. They are the "truth" a renderer is
//  checked against.
//

import TrimlyMediaKitTestSupport
import Foundation
import Testing
@testable import Trimly360Kit

@Suite("Spherical math")
struct SphericalMathTests {
    private let degree = SphericalMath.degree

    /// The calibration of the real X3 photo, levelled by its accelerometer.
    private func x3() throws -> LensCalibration {
        var calibration = try #require(Insta360Calibration.parseV3(Insta360Stub.x3OffsetV3))
        calibration.downBody = Leveling.downBodyFromAccelerometer(Insta360Stub.x3Accelerometer)
        return calibration
    }

    // MARK: - Rotations

    @Test("rotations turn the axes the standard way")
    func rotations() {
        let x = Vec3(1, 0, 0), y = Vec3(0, 1, 0), z = Vec3(0, 0, 1)
        #expect(Approx.equal(Mat3.rotationZ(.pi / 2).apply(x), y, tolerance: 1e-9))
        #expect(Approx.equal(Mat3.rotationX(.pi / 2).apply(y), z, tolerance: 1e-9))
        #expect(Approx.equal(Mat3.rotationY(.pi / 2).apply(z), x, tolerance: 1e-9))
        #expect(Approx.equal((Mat3.rotationZ(0.3) * Mat3.rotationZ(0.4)).apply(x), Mat3.rotationZ(0.7).apply(x), tolerance: 1e-9))
        #expect(Approx.equal(Mat3.rotationX(0.3) * Mat3.rotationX(0.3).transposed, .identity, tolerance: 1e-12))
        #expect(Mat3.identity.determinant == 1)
        #expect(Mat3(rows: Vec3(1, 2, 3), Vec3(4, 5, 6), Vec3(7, 8, 9)).at(1, 2) == 6)
        #expect(Mat3(columns: Vec3(1, 2, 3), Vec3(4, 5, 6), Vec3(7, 8, 9)).column(1) == Vec3(4, 5, 6))
    }

    @Test("a quaternion is a proper rotation, nil when too short to have one")
    func quaternion() throws {
        let m = try #require(Mat3.quaternion(w: 0.7071067811865476, x: 0.7071067811865476, y: 0, z: 0))
        #expect(Approx.equal(m, Mat3.rotationX(.pi / 2), tolerance: 1e-9))
        let scaled = try #require(Mat3.quaternion(w: 2, x: 0, y: 0, z: 0))
        #expect(Approx.equal(scaled, .identity, tolerance: 1e-12))
        #expect(Mat3.quaternion(w: 0, x: 0, y: 0, z: 0) == nil)
    }

    @Test("the roll is mirrored about the nearest quarter turn")
    func mirroredRoll() {
        #expect(Approx.equal(LensProjection.mirroredRoll(89.510), 90.490, tolerance: 1e-9))
        #expect(Approx.equal(LensProjection.mirroredRoll(89.487), 90.513, tolerance: 1e-9))
        #expect(LensProjection.mirroredRoll(90) == 90)
        #expect(Approx.equal(LensProjection.mirroredRoll(0.3), -0.3, tolerance: 1e-12))
        #expect(Approx.equal(LensProjection.mirroredRoll(-91), -89, tolerance: 1e-12))
        #expect(Approx.equal(LensProjection.mirroredRoll(180.4), 179.6, tolerance: 1e-9))
    }

    @Test("lenses are posed with the mirrored roll, lens 1 looking the other way")
    func lensPose() throws {
        let lens = Lens(cx: 0, cy: 0, yaw: 0, pitch: 0, roll: 90)
        let bodyX = Vec3(1, 0, 0), bodyZ = Vec3(0, 0, 1)
        let lensAxis = Vec3(0, 0, 1), imageDown = Vec3(0, 1, 0)
        // Sensors sideways: body x, gravity of the upright camera, is down in the image of both lenses
        #expect(Approx.equal(LensProjection.lensPose(lens, index: 0).apply(bodyX), imageDown, tolerance: 1e-12))
        #expect(Approx.equal(LensProjection.lensPose(lens, index: 1).apply(bodyX), imageDown, tolerance: 1e-12))
        #expect(Approx.equal(LensProjection.lensPose(lens, index: 0).apply(bodyZ), lensAxis, tolerance: 1e-12))
        #expect(Approx.equal(LensProjection.lensPose(lens, index: 1).apply(Vec3(0, 0, -1)), lensAxis, tolerance: 1e-12))
        // A roll of 89.51 degrees turns by 90.49: body x leans to -x in the image, not to +x
        let rolled = LensProjection.lensPose(try x3().lenses[0], index: 0).apply(bodyX)
        #expect(Approx.equal(rolled.x, -sin(0.49 * degree), tolerance: 2e-3))
        #expect(rolled.x < 0)
    }

    // MARK: - Gravity and the body frame

    @Test("the accelerometer of the X3 maps to the body frame")
    func downBody() {
        #expect(Leveling.downBodyFromAccelerometer(nil) == Vec3(1, 0, 0))
        #expect(Leveling.downBodyFromAccelerometer(Vec3(0, 0, 0)) == Vec3(1, 0, 0))
        #expect(Leveling.downBodyFromAccelerometer(Vec3(-9.81, 0, 0)) == Vec3(1, 0, 0))
        // The prototype of the stitch, for the accelerometer of the MakerNote of the real photo
        let down = Leveling.downBodyFromAccelerometer(Insta360Stub.x3Accelerometer)
        #expect(Approx.equal(down, Vec3(0.98920772, -0.08082998, -0.12220717), tolerance: 1e-8))
    }

    @Test("the body frame looks along lens 1 laid level, with gravity down in the view")
    func bodyFrame() {
        let upright = Leveling.bodyFrame(down: Vec3(1, 0, 0))
        #expect(Approx.equal(upright.apply(Vec3(0, 0, 1)), Vec3(0, 0, -1), tolerance: 1e-9))
        #expect(Approx.equal(upright.apply(Vec3(0, 1, 0)), Vec3(1, 0, 0), tolerance: 1e-9))
        #expect(Approx.equal(upright.apply(Vec3(1, 0, 0)), Vec3(0, 1, 0), tolerance: 1e-9))

        let down = Leveling.downBodyFromAccelerometer(Insta360Stub.x3Accelerometer)
        let tilted = Leveling.bodyFrame(down: down)
        #expect(Approx.equal(tilted.column(1), down, tolerance: 1e-12))
        #expect(abs(tilted.column(2).x) < 0.2, "forward stays near the axis of lens 1")
        #expect(tilted.column(2).z < -0.99)
    }

    @Test("the body frame is a proper rotation for any gravity, lens 1 pointing straight down included")
    func bodyFrameIsRotation() {
        for down in [Vec3(1, 0, 0), Vec3(0.3, -0.5, 0.8), Vec3(0, 0, 1), Vec3(0, 0, -2), Vec3(0, 0, 0)] {
            let g = Leveling.bodyFrame(down: down)
            let columns = (0..<3).map { g.column($0) }
            for i in 0..<3 {
                for j in 0..<3 {
                    #expect(Approx.equal((columns[i] * columns[j]).sum(), i == j ? 1 : 0, tolerance: 1e-12), "gravity \(down)")
                }
            }
            #expect(Approx.equal(g.determinant, 1, tolerance: 1e-12), "gravity \(down)")
        }
    }

    @Test("viewToLens gives a shader the pose of each lens after the levelling")
    func viewToLens() throws {
        let calibration = try x3()
        let rotations = LensProjection.viewToLens(calibration)
        #expect(rotations.count == 2)
        for i in 0..<2 {
            let expected = LensProjection.lensPose(calibration.lenses[i], index: i) * Leveling.bodyFrame(down: calibration.downBody)
            #expect(Approx.equal(rotations[i], expected, tolerance: 1e-15))
        }
        // A lens that gives its rotation whole (DJI) is taken as it is
        var given = calibration
        given.lenses[1].viewToLens = Mat3.rotationZ(0.1)
        #expect(LensProjection.viewToLens(given)[1] == Mat3.rotationZ(0.1))
    }

    // MARK: - Directions

    @Test("equirect directions put longitude 0 in the middle and the top row up")
    func equirectDirections() {
        let corner = SphericalMath.equirectAngles(i: 0, j: 0, width: 4, height: 2)
        #expect(Approx.equal(corner.lon, -0.75 * .pi, tolerance: 1e-12))
        #expect(Approx.equal(corner.lat, 0.25 * .pi, tolerance: 1e-12))
        #expect(Approx.equal(SphericalMath.directionForEquirect(i: 1000, j: 500, width: 2000, height: 1000), Vec3(0, 0, 1), tolerance: 4e-3))
        #expect(Approx.equal(SphericalMath.directionForEquirect(i: 0, j: 0, width: 2000, height: 1000).y, -1, tolerance: 1e-4))
        #expect(Approx.equal(SphericalMath.directionForEquirect(i: 0, j: 999, width: 2000, height: 1000).y, 1, tolerance: 1e-4))
        #expect(Approx.equal(SphericalMath.viewDirection(lon: .pi / 2, lat: 0), Vec3(1, 0, 0), tolerance: 1e-12))
        // And back
        for (lon, lat) in [(0.0, 0.0), (1.0, 0.3), (-2.0, -0.5), (3.0, 1.2), (-3.1, -1.5)] {
            let back = SphericalMath.lonLat(of: SphericalMath.viewDirection(lon: lon, lat: lat))
            #expect(Approx.equal(back.lon, lon, tolerance: 1e-9) && Approx.equal(back.lat, lat, tolerance: 1e-9), "lon \(lon) lat \(lat)")
        }
    }

    // MARK: - Projections

    @Test("the optical axis lands on the centre of the lens")
    func axisOnCentre() throws {
        let lens0 = try x3().lenses[0]
        #expect(LensProjection.mei(lens0, Vec3(0, 0, 1)) == CanvasPoint(lens0.cx, lens0.cy))
    }

    @Test("a Mei lens is read up to 100 degrees off axis")
    func meiRange() throws {
        let lens0 = try x3().lenses[0]
        func at(_ degrees: Double) -> Vec3 { Vec3(sin(degrees * degree), 0, cos(degrees * degree)) }
        #expect(LensProjection.mei(lens0, at(99)) != nil)
        #expect(LensProjection.mei(lens0, at(100.5)) == nil)
        #expect(LensProjection.mei(Lens(cx: 0, cy: 0, radius: 10), at(10)) == nil)
        // About 2886 canvas pixels from the centre at 100 degrees on the X3, in a half square of 2976
        let edge = try #require(LensProjection.mei(lens0, at(99.99)))
        #expect(Approx.equal(edge.x - lens0.cx, 2886, tolerance: 15))
    }

    @Test("an equidistant lens moves linearly with the angle, its radius at 100 degrees")
    func equidistant() throws {
        let lens = Lens(cx: 2000, cy: 1500, radius: 1000)
        let half = try #require(LensProjection.equidistant(lens, Vec3(sin(50 * degree), 0, cos(50 * degree))))
        #expect(Approx.equal(half.x, 2500, tolerance: 1e-9) && Approx.equal(half.y, 1500, tolerance: 1e-9))
        let below = try #require(LensProjection.equidistant(lens, Vec3(0, sin(80 * degree), cos(80 * degree))))
        #expect(Approx.equal(below.x, 2000, tolerance: 1e-9) && Approx.equal(below.y, 2300, tolerance: 1e-9))
        #expect(LensProjection.equidistant(lens, Vec3(0, 0, 1)) == CanvasPoint(2000, 1500))
        #expect(LensProjection.equidistant(lens, Vec3(1, 0, cos(100 * degree))) == nil)
    }

    @Test("Kannala-Brandt puts the radii of the rear lens of OSVplat where its bundle adjustment does, k5 included")
    func kannalaBrandtRadii() throws {
        let lens = Lens(cx: 1920, cy: 1920, fx: 1043.0132, fy: 1043.0132,
                        k1: 0.0659303, k2: -0.00934961, k3: 0.00795592, k4: -0.00577805, k5: 0.000818)
        func radius(_ degrees: Double) throws -> Double {
            let theta = degrees * degree
            let pixel = try #require(LensProjection.kannalaBrandt(lens, Vec3(sin(theta), 0, cos(theta)), maxTheta: 100))
            return pixel.x - lens.cx
        }
        for (degrees, expected, adjusted) in [(30.0, 555.68, nil), (60.0, 1162.68, 1162.0), (80.0, 1589.60, 1586.0),
                                              (85.0, 1688.62, 1685.0), (90.0, 1779.12, 1775.0), (95.0, 1857.87, 1850.0)] as [(Double, Double, Double?)] {
            let r = try radius(degrees)
            #expect(Approx.equal(r, expected, tolerance: 0.05), "\(degrees) degrees")
            if let adjusted { #expect(abs(r - adjusted) / adjusted < 0.005, "\(degrees) degrees") }
        }
        // Past the image circle of the Osmo 360, nothing
        let theta = 95 * degree
        #expect(LensProjection.kannalaBrandt(lens, Vec3(sin(theta), 0, cos(theta))) == nil)
        #expect(LensProjection.kannalaBrandt(lens, Vec3(1, 0, 0)) != nil)
    }

    @Test("the DJI lens rotation and the view-to-world frame match the documented matrices")
    func djiRotation() {
        // Lens 1 of the nominal Osmo 360 looks forward: M(0, 90, 0) · viewToWorld is the identity
        let front = LensProjection.djiLensRotation(yaw: 0, pitch: 90, roll: 0) * LensProjection.djiViewToWorld
        #expect(Approx.equal(front, .identity, tolerance: 1e-12))
        let rear = LensProjection.djiLensRotation(yaw: 180, pitch: 90, roll: 0) * LensProjection.djiViewToWorld
        #expect(Approx.equal(rear, Mat3([-1, 0, 0, 0, 1, 0, 0, 0, -1]), tolerance: 1e-12))
        // View right is world -y, view down world -z, view forward world +x
        #expect(LensProjection.djiViewToWorld.apply(Vec3(1, 0, 0)) == Vec3(0, -1, 0))
        #expect(LensProjection.djiViewToWorld.apply(Vec3(0, 1, 0)) == Vec3(0, 0, -1))
        #expect(LensProjection.djiViewToWorld.apply(Vec3(0, 0, 1)) == Vec3(1, 0, 0))
    }

    // MARK: - Blending

    @Test("a lens fades out between 85 and 95 degrees")
    func blending() {
        #expect(LensBlend.weight(thetaDegrees: 60) == 1)
        #expect(LensBlend.weight(thetaDegrees: 85) == 1)
        #expect(Approx.equal(LensBlend.weight(thetaDegrees: 90), 0.5, tolerance: 1e-12))
        #expect(LensBlend.weight(thetaDegrees: 95) == 0)
        #expect(LensBlend.weight(thetaDegrees: 99) == 0)
        #expect(Approx.equal(LensBlend.weight(thetaDegrees: 87.5) + LensBlend.weight(thetaDegrees: 92.5), 1, tolerance: 1e-12))
        #expect(LensBlend.weight(thetaDegrees: 88) > LensBlend.weight(thetaDegrees: 89))
        #expect(LensBlend.weight(thetaDegrees: 90, start: 87, end: 93) == 0.5)
    }

    @Test("weights add up to 1, the closest lens is taken alone when none has weight, nothing when none sees")
    func blendResolution() {
        let both = LensBlend.resolve([(index: 0, theta: 88, weight: 0.6), (index: 1, theta: 92, weight: 0.4)])
        #expect(both.map(\.index) == [0, 1])
        #expect(Approx.equal(both.map(\.weight), [0.6, 0.4], tolerance: 1e-12))
        let unequal = LensBlend.resolve([(index: 0, theta: 80, weight: 1), (index: 1, theta: 92, weight: 0.3)])
        #expect(Approx.equal(unequal.map(\.weight), [1 / 1.3, 0.3 / 1.3], tolerance: 1e-12))
        // A lens past the blend adds nothing: left out rather than read for nothing
        let past = LensBlend.resolve([(index: 0, theta: 60, weight: 1), (index: 1, theta: 99, weight: 0)])
        #expect(past.map(\.index) == [0] && past[0].weight == 1)
        let closest = LensBlend.resolve([(index: 0, theta: 97, weight: 0), (index: 1, theta: 96, weight: 0)])
        #expect(closest.map(\.index) == [1] && closest[0].weight == 1)
        #expect(LensBlend.resolve([]).isEmpty)
    }
}
