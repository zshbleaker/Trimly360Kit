//
//  LensSamplingTests.swift
//  Trimly360KitTests
//
//  Where a direction of the sphere lands on the lens frames: the
//  `FisheyePairSampler` against the pixel positions raw360-formats' prototype
//  of the stitch computed on a real X3 calibration (its `samplePixel` cases),
//  the nominal calibrations, the frame-pixel scaling and the sensor window of
//  the Insta360 videos (field 27), and the Osmo 360 lens poses.
//

import TrimlyMediaKitTestSupport
@_spi(Trimly360Kit) import TrimlyMediaKit
import Foundation
import Testing
@testable import Trimly360Kit

@Suite("Lens sampling")
struct LensSamplingTests {
    private let degree = SphericalMath.degree

    // The X3 photo's 72 MP frame
    private let width = 11968
    private let height = 5984

    private func x3() throws -> LensCalibration {
        var calibration = try #require(Insta360Calibration.parseV3(Insta360Stub.x3OffsetV3))
        calibration.downBody = Leveling.downBodyFromAccelerometer(Insta360Stub.x3Accelerometer)
        return calibration
    }

    private func samplePixel(_ calibration: LensCalibration, _ frameWidth: Int, _ frameHeight: Int, _ lon: Double, _ lat: Double) -> [(lens: Int, sample: RawSample)] {
        FisheyePairSampler.sideBySide(calibration: calibration, frameWidth: frameWidth, frameHeight: frameHeight)
            .lensSamples(for: SphericalMath.viewDirection(lon: lon, lat: lat))
    }

    private func expectSamples(
        _ samples: [(lens: Int, sample: RawSample)],
        _ expected: [(Int, Double, Double, Double)],
        _ reason: String,
        sourceLocation: SourceLocation = #_sourceLocation
    ) {
        let total = expected.reduce(0.0) { $0 + $1.3 }
        #expect(samples.count == expected.count, Comment(rawValue: reason), sourceLocation: sourceLocation)
        for (actual, (lens, x, y, weight)) in zip(samples, expected) {
            #expect(actual.lens == lens, Comment(rawValue: reason), sourceLocation: sourceLocation)
            #expect(Approx.equal(actual.sample.x, x, tolerance: 1e-4), "\(reason): x \(actual.sample.x) vs \(x)", sourceLocation: sourceLocation)
            #expect(Approx.equal(actual.sample.y, y, tolerance: 1e-4), "\(reason): y \(actual.sample.y) vs \(y)", sourceLocation: sourceLocation)
            #expect(Approx.equal(actual.sample.weight, weight / total, tolerance: 1e-9), Comment(rawValue: reason), sourceLocation: sourceLocation)
        }
    }

    @Test("samplePixel matches the prototype of the stitch on a real X3 calibration")
    func prototypeCases() throws {
        let calibration = try x3()
        let cases: [(Double, Double, [(Int, Double, Double, Double)])] = [
            (0.0, 0.0, [(1, 8996.31389767046, 2823.327976401671, 1)]),
            (1.0, 0.3, [(1, 10677.499999277406, 2439.0583802395777, 1)]),
            (-2.0, -0.5, [(0, 4854.524842446458, 4052.329350255675, 1)]),
            (3.0, 1.2, [(0, 2745.7723786888637, 1224.2829168552112, 1)]),
            (0.5, -1.4, [(1, 8968.346137479013, 5215.31265584399, 1)]),
            (.pi / 2, 0.1, [
                (0, 322.7702348679374, 2948.2439238953725, 0.5985043487682111),
                (1, 11666.845324265989, 2989.352812624088, 0.4085804086030531),
            ]),
            (-.pi / 2, 0.0, [
                (0, 5642.941833648929, 2823.5916072466625, 0.5053267105053574),
                (1, 6326.732490650213, 2771.98516713095, 0.4875104876875901),
            ]),
        ]
        for (lon, lat, expected) in cases {
            expectSamples(samplePixel(calibration, width, height, lon, lat), expected, "lon \(lon), lat \(lat)")
        }
    }

    @Test("lands on the centre of lens 0 behind the view, and of lens 1 ahead")
    func centres() throws {
        var calibration = try x3()
        calibration.downBody = Vec3(1, 0, 0)
        let scale = Double(height) / calibration.canvasSquare

        let behind = samplePixel(calibration, width, height, .pi, 0)
        #expect(behind.count == 1 && behind[0].lens == 0 && behind[0].sample.weight == 1)
        #expect(Approx.equal(behind[0].sample.x, calibration.lenses[0].cx * scale, tolerance: 3))
        #expect(Approx.equal(behind[0].sample.y, calibration.lenses[0].cy * scale, tolerance: 3))

        let ahead = samplePixel(calibration, width, height, 0, 0)
        #expect(ahead.count == 1 && ahead[0].lens == 1)
        #expect(Approx.equal(ahead[0].sample.x, calibration.lenses[1].cx * scale, tolerance: 3))
        #expect(Approx.equal(ahead[0].sample.y, calibration.lenses[1].cy * scale, tolerance: 3))
    }

    @Test("shares the seam half and half, and gives a direction 95 degrees off a lens to the other")
    func seam() {
        let calibration = Insta360Calibration.nominalX3(frameSquare: 2976)
        let seam = samplePixel(calibration, 5952, 2976, .pi / 2, 0)
        #expect(seam.map(\.lens) == [0, 1])
        #expect(Approx.equal(seam.map(\.sample.weight), [0.5, 0.5], tolerance: 1e-9))
        #expect((0...2976).contains(seam[0].sample.x))
        #expect((2976...5952).contains(seam[1].sample.x))

        // 95 degrees off lens 0 is 85 off lens 1
        let past = samplePixel(calibration, 5952, 2976, 85 * degree, 0)
        #expect(past.count == 1 && past[0].lens == 1 && past[0].sample.weight == 1)

        let within = samplePixel(calibration, 5952, 2976, 87.5 * degree, 0)
        #expect(Approx.equal(within.map(\.sample.weight), [0.15625, 0.84375], tolerance: 1e-9))
    }

    @Test("takes the lens closer to its axis alone when no lens has weight, and nothing when none sees")
    func closestAlone() {
        let nominal = Insta360Calibration.nominalX3(frameSquare: 2976)
        func away(_ lens: Lens) -> Lens {
            Lens(cx: -100_000, cy: lens.cy, yaw: 0, pitch: 0, roll: 90, xi: lens.xi, fx: lens.fx, fy: lens.fy)
        }
        var lens1Away = nominal
        lens1Away.lenses[1] = away(nominal.lenses[1])
        // 97 degrees off lens 0, whose weight is 0 there; lens 1 lands off its square
        let alone = samplePixel(lens1Away, 5952, 2976, 83 * degree, 0)
        #expect(alone.count == 1 && alone[0].lens == 0 && alone[0].sample.weight == 1)

        var bothAway = nominal
        bothAway.lenses = [away(nominal.lenses[0]), away(nominal.lenses[1])]
        #expect(samplePixel(bothAway, 5952, 2976, 83 * degree, 0).isEmpty)
    }

    @Test("draws an equidistant calibration too")
    func equidistantCalibration() throws {
        let calibration = try #require(Insta360Calibration.parseV1(Insta360Stub.x3OffsetV1))
        let scale = Double(height) / calibration.canvasSquare
        let behind = samplePixel(calibration, width, height, .pi, 0)
        #expect(behind.count == 1 && behind[0].lens == 0)
        #expect(Approx.equal(behind[0].sample.x, calibration.lenses[0].cx * scale, tolerance: 25))
        #expect(Approx.equal(behind[0].sample.y, calibration.lenses[0].cy * scale, tolerance: 25))
    }

    @Test("the nominal X3 centres its lenses in their squares")
    func nominalX3() {
        let calibration = Insta360Calibration.nominalX3(frameSquare: 2976)
        #expect(calibration.model == .mei)
        #expect(calibration.source == .nominal)
        #expect(calibration.canvasSquare == 2976)
        #expect(calibration.downBody == Vec3(1, 0, 0))
        let lens0 = calibration.lenses[0], lens1 = calibration.lenses[1]
        #expect(lens0.cx == 1488 && lens0.cy == 1488)
        #expect(lens1.cx == 4464 && lens1.cy == 1488)
        for lens in calibration.lenses {
            #expect(lens.xi == 1.948)
            #expect(Approx.equal(lens.fx ?? 0, 0.777 * 2976, tolerance: 1e-9))
            #expect(lens.fy == lens.fx)
            #expect(lens.k1 == 0.39 && lens.k2 == 1.28 && lens.k3 == -3.94 && lens.p1 == 0 && lens.p2 == 0)
            #expect(lens.yaw == 0 && lens.pitch == 0 && lens.roll == 90)
        }
        let behind = samplePixel(calibration, 5952, 2976, .pi, 0)
        #expect(Approx.equal(behind[0].sample.x, 1488, tolerance: 1e-6) && Approx.equal(behind[0].sample.y, 1488, tolerance: 1e-6))
        let ahead = samplePixel(calibration, 5952, 2976, 0, 0)
        #expect(Approx.equal(ahead[0].sample.x, 4464, tolerance: 1e-6) && Approx.equal(ahead[0].sample.y, 1488, tolerance: 1e-6))
    }

    @Test("a calibration scaled to the pixels of a frame draws the same")
    func scaledToFrame() throws {
        let calibration = try x3()
        let scaled = calibration.scaled(toFrameSquare: height)
        let scale = Double(height) / 5952
        #expect(scaled.canvasSquare == Double(height))
        #expect(Approx.equal(scaled.lenses[0].cx, 2967.48 * scale, tolerance: 1e-9))
        #expect(Approx.equal(scaled.lenses[1].fy ?? 0, 4615.53 * scale, tolerance: 1e-9))
        #expect(scaled.lenses[0].xi == calibration.lenses[0].xi)
        #expect(scaled.lenses[0].roll == calibration.lenses[0].roll)
        #expect(scaled.lenses[0].k3 == calibration.lenses[0].k3)
        #expect(scaled.downBody == calibration.downBody)
        for (lon, lat) in [(0.0, 0.0), (1.0, 0.3), (-.pi / 2, 0.0), (3.0, 1.2)] {
            let original = samplePixel(calibration, width, height, lon, lat)
            let again = samplePixel(scaled, width, height, lon, lat)
            #expect(again.count == original.count)
            for (a, b) in zip(original, again) {
                #expect(Approx.equal(a.sample.x, b.sample.x, tolerance: 1e-6))
                #expect(Approx.equal(a.sample.y, b.sample.y, tolerance: 1e-6))
                #expect(Approx.equal(a.sample.weight, b.sample.weight, tolerance: 1e-12))
            }
        }
        let v1 = try #require(Insta360Calibration.parseV1(Insta360Stub.x3OffsetV1)).scaled(toFrameSquare: 2976)
        #expect(Approx.equal(v1.lenses[0].radius ?? 0, 2905.88 / 2, tolerance: 1e-9))
        #expect(v1.lenses[0].fx == nil)
    }

    /// The window of field 27: on X5 two-track files the frames show 5312 of
    /// the 5376 square, centred, and the seam is sharpest there (raw360
    /// docs/insta360.md, "From canvas pixels to frame pixels").
    @Test("the sensor window of a video moves the frame rect of each lens inside its area")
    func sensorWindow() {
        var calibration = LensCalibration(model: .mei, lenses: [Lens(cx: 2688, cy: 2688), Lens(cx: 2688 + 5376, cy: 2688)], canvasSquare: 5376)
        #expect(calibration.frameRect(ofLens: 0) == CanvasRect(x: 0, y: 0, width: 5376, height: 5376))
        #expect(calibration.frameRect(ofLens: 1) == CanvasRect(x: 5376, y: 0, width: 5376, height: 5376))

        calibration.window = SensorWindow(sourceWidth: 5376, sourceHeight: 5376, width: 5312, height: 5312, offsetX: 0, offsetY: 0)
        #expect(calibration.frameRect(ofLens: 0) == CanvasRect(x: 32, y: 32, width: 5312, height: 5312))
        #expect(calibration.frameRect(ofLens: 1) == CanvasRect(x: 5376 + 32, y: 32, width: 5312, height: 5312))

        // The X4: areas of 8000 x 6000, a window of 5632 moved by the offsets
        var x4 = LensCalibration(model: .mei, lenses: [Lens(cx: 4000, cy: 3000), Lens(cx: 12000, cy: 3000)], areaWidth: 8000, areaHeight: 6000)
        x4.window = SensorWindow(sourceWidth: 8000, sourceHeight: 6000, width: 5632, height: 5632, offsetX: 10, offsetY: -4)
        #expect(x4.frameRect(ofLens: 1) == CanvasRect(x: 8000 + 1184 + 10, y: 184 - 4, width: 5632, height: 5632))

        // Sampling through the window: the axis of a lens lands where its cx sits inside the window
        let sampler = FisheyePairSampler(calibration: calibration, regions: FisheyePairSampler.wholeTextureRegions([1, 0]),
                                         textureSizes: [TextureSize(width: 3840, height: 3840), TextureSize(width: 3840, height: 3840)])
        var centred = calibration
        centred.lenses[0].xi = 1.948; centred.lenses[0].fx = 4000; centred.lenses[0].fy = 4000
        centred.lenses[1].xi = 1.948; centred.lenses[1].fx = 4000; centred.lenses[1].fy = 4000
        let centredSampler = FisheyePairSampler(calibration: centred, regions: sampler.regions, textureSizes: sampler.textureSizes)
        let ahead = centredSampler.lensSamples(for: Vec3(0, 0, 1))
        #expect(ahead.count == 1 && ahead[0].lens == 1 && ahead[0].sample.texture == 0)
        #expect(Approx.equal(ahead[0].sample.x, (2688 - 32) / 5312 * 3840, tolerance: 1e-6))
        #expect(Approx.equal(ahead[0].sample.y, (2688 - 32) / 5312 * 3840, tolerance: 1e-6))
    }

    @Test("the DJI calibration gives each lens its rotation whole, within the documented matrices")
    func djiLensPoses() throws {
        let dji = try #require(DJICamdBox.parseRecords(Data(DJIOSVStub.camdRecords())))
        let viewToLens0 = Mat3([-0.999691, -0.023657, 0.007672, -0.023572, 0.999662, 0.010951, -0.007928, 0.010766, -0.999911])
        let viewToLens1 = Mat3([0.999933, -0.007031, -0.009205, 0.007135, 0.999911, 0.011292, 0.009124, -0.011357, 0.999894])
        let rotations = LensProjection.viewToLens(dji.calibration)
        #expect(Approx.equal(rotations[0], viewToLens0, tolerance: 1e-5))
        #expect(Approx.equal(rotations[1], viewToLens1, tolerance: 1e-5))
        // The rear lens looks backwards, the front one forwards, and both are proper rotations
        #expect(rotations[0].apply(Vec3(0, 0, -1)).z > 0.999)
        #expect(rotations[1].apply(Vec3(0, 0, 1)).z > 0.999)
        for rotation in rotations { #expect(Approx.equal(rotation.determinant, 1, tolerance: 1e-6)) }
    }
}
