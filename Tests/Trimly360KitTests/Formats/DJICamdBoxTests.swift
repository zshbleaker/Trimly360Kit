//
//  DJICamdBoxTests.swift
//  Trimly360KitTests
//
//  The calibration of the DJI Osmo 360 in the camd box of its .osv files: the
//  walk to the box, the 256 KiB of its mdat, the DewarpParams slots, the
//  quaternion placement of lens 1 and the nominal fallback. Ported from
//  raw360-formats `test/dji_osv_test.dart`.
//

import TrimlyMediaKitTestSupport
import Foundation
import Testing
@testable import Trimly360Kit

@Suite("DJI camd box")
struct DJICamdBoxTests {
    typealias S = DJIOSVStub

    // The view to lens matrices of the sample (raw360 docs/dji-osv.md)
    private let viewToLens0 = Mat3([-0.999691, -0.023657, 0.007672, -0.023572, 0.999662, 0.010951, -0.007928, 0.010766, -0.999911])
    private let viewToLens1 = Mat3([0.999933, -0.007031, -0.009205, 0.007135, 0.999911, 0.011292, 0.009124, -0.011357, 0.999894])

    private func read(_ data: Data) throws -> (DJIOSVCalibration?, RecordingByteSource) {
        let source = RecordingByteSource(data)
        return (try DJICamdBox.read(source), source)
    }

    /// The angle in degrees of the rotation between two rotation matrices.
    private func angleBetween(_ a: Mat3, _ b: Mat3) -> Double {
        let trace = zip(a.values, b.values).reduce(0.0) { $0 + $1.0 * $1.1 }
        return acos(min(max((trace - 1) / 2, -1), 1)) / SphericalMath.degree
    }

    @Test("reads the camera and the Kannala-Brandt calibration of the camd box of an Osmo 360 file")
    func sample() throws {
        let (dji, source) = try read(S.osvFile())
        let d = try #require(dji)
        #expect(d.model == S.model && d.serial == S.serial && d.firmware == S.firmware && d.schema == DJICamdBox.schema)
        let calibration = d.calibration
        #expect(calibration.model == .kannalaBrandt)
        #expect(calibration.source == .file)
        #expect(calibration.canvasSquare == 3840)
        #expect(calibration.serial == S.serial && calibration.cameraModel == S.model)
        #expect(calibration.maxTheta == 94 && calibration.blendStart == 87 && calibration.blendEnd == 93)
        #expect(calibration.downBody == Vec3(1, 0, 0) && calibration.gravity == .none)

        let lens0 = calibration.lenses[0], lens1 = calibration.lenses[1]
        #expect(Approx.equal(lens0.cx, 1920.85339355, tolerance: 1e-4) && Approx.equal(lens0.cy, 1916.73022461, tolerance: 1e-4))
        #expect(Approx.equal(lens0.fx ?? 0, 1046.37927246, tolerance: 1e-4) && Approx.equal(lens0.fy ?? 0, 1046.16796875, tolerance: 1e-4))
        #expect(Approx.equal(lens1.cx, 1910.76611328 + 3840, tolerance: 1e-4) && Approx.equal(lens1.cy, 1916.24243164, tolerance: 1e-4))
        #expect(Approx.equal(lens0.k1, 0.068134, tolerance: 1e-7) && Approx.equal(lens0.k2, -0.013797, tolerance: 1e-7))
        #expect(Approx.equal(lens0.k3, 0.0117944, tolerance: 1e-7) && Approx.equal(lens0.k4, -0.00733225, tolerance: 1e-8))
        #expect(Approx.equal(lens0.k5, 0.00104408, tolerance: 1e-8) && Approx.equal(lens1.k5, 0.00095551, tolerance: 1e-8))
        #expect(Approx.equal(lens0.yaw, 179.5457, tolerance: 1e-4) && Approx.equal(lens0.pitch, 90.616882, tolerance: 1e-5))
        #expect(Approx.equal(lens0.roll, -1.3556259, tolerance: 1e-6))
        #expect(lens0.xi == nil)
        #expect(lens0.p1 == 0 && lens0.p2 == 0, "the tangential pair is left out")
        #expect(Approx.equal(try #require(lens0.viewToLens), viewToLens0, tolerance: 1e-5))
        #expect(Approx.equal(try #require(lens1.viewToLens), viewToLens1, tolerance: 1e-5))
        // The camd box takes a read for its first bytes, its media data being in them: the walk to it, then that
        #expect(source.reads.filter { $0.count > 16 }.count == 2, "\(source.reads)")
        #expect(source.bytesRead < 300 * 1024)
    }

    @Test("places lens 1 by its yaw, pitch and roll without the quaternions, within 1.5 degrees of them")
    func byAngles() throws {
        let file = S.osvFile(camd: S.camdBox(S.camdRecords(config: S.config(calibration: S.sampleCalibration(withQuaternion: false)))))
        let calibration = try #require(read(file).0).calibration
        let lens0 = calibration.lenses[0], lens1 = calibration.lenses[1]
        #expect(Approx.equal(try #require(lens0.viewToLens), viewToLens0, tolerance: 1e-5), "lens 0 is placed by its angles either way")
        let byAngles = LensProjection.djiLensRotation(yaw: lens1.yaw, pitch: lens1.pitch, roll: lens1.roll) * LensProjection.djiViewToWorld
        let given = try #require(lens1.viewToLens)
        #expect(Approx.equal(given, byAngles, tolerance: 1e-12))
        let angle = angleBetween(given, viewToLens1)
        #expect(angle > 0.01 && angle < 1.5)
    }

    @Test("finds a calibration in another field of the config, by its content, as the Avata 360 keeps it")
    func otherField() throws {
        let config = S.config(calibration: S.calibration([
            1: S.zeroSlot(), 2: S.zeroSlot(), 3: S.dewarpSlot(S.lens0), 4: S.dewarpSlot(S.lens1),
        ]), calibrationField: 5)
        let calibration = try #require(read(S.osvFile(camd: S.camdBox(S.camdRecords(config: config)))).0).calibration
        #expect(Approx.equal(calibration.lenses[0].cx, S.lens0.cx, tolerance: 1e-3))
        #expect(Approx.equal(calibration.lenses[1].cx, S.lens1.cx + 3840, tolerance: 1e-3))
    }

    @Test("skips a slot whose first sub-fields are not all floats")
    func brokenSlot() throws {
        let broken = Insta360Stub.pbVarintField(1, 1046) + Array(S.dewarpSlot(S.lens0).dropFirst(5))
        let calibration = S.calibration([1: broken, 2: S.dewarpSlot(S.lens0), 3: S.dewarpSlot(S.lens1)])
        let dji = try #require(read(S.osvFile(camd: S.camdBox(S.camdRecords(config: S.config(calibration: calibration))))).0)
        #expect(Approx.equal(dji.calibration.lenses[1].cx, S.lens1.cx + 3840, tolerance: 1e-3))
    }

    @Test("gives nothing without a camd box, without media data in it, or without a populated pair")
    func nothing() throws {
        #expect(try read(MP4Fixture.file(S.osvMoov(), moovAtEnd: true)).0 == nil)
        #expect(try read(S.osvFile(camd: S.camdBox([]))).0 == nil)
        var zeros: [Int: [UInt8]] = [:]
        for slot in 1...10 { zeros[slot] = S.zeroSlot() }
        #expect(try read(S.osvFile(camd: S.camdBox(S.camdRecords(config: S.config(calibration: S.calibration(zeros)))))).0 == nil)
        // One populated slot is not a pair
        #expect(try read(S.osvFile(camd: S.camdBox(S.camdRecords(config: S.config(calibration: S.calibration([1: S.dewarpSlot(S.lens0)])))))).0 == nil)
        // A lens that is not square
        let notSquare = S.calibration([1: S.dewarpSlot(S.lens0, width: 3840, height: 2160), 2: S.dewarpSlot(S.lens1)])
        #expect(try read(S.osvFile(camd: S.camdBox(S.camdRecords(config: S.config(calibration: notSquare))))).0 == nil)
        // Damaged records: no failure
        #expect(try read(S.osvFile(camd: S.camdBox((0..<500).map { UInt8($0 * 37 % 256) }))).0 == nil)
    }

    @Test("reads the header even with a schema of another name")
    func otherSchema() throws {
        let dji = try #require(read(S.osvFile(camd: S.camdBox(S.camdRecords(header: S.header(schema: "dvtm_oq102.proto"))))).0)
        #expect(dji.schema == "dvtm_oq102.proto")
        #expect(dji.model == S.model)
    }

    @Test("the nominal Osmo 360 gives the mean lenses of two units, rear and front, the camera upright")
    func nominal() throws {
        let calibration = DJICamdBox.nominalOsmo360()
        #expect(calibration.model == .kannalaBrandt)
        #expect(calibration.source == .nominal)
        #expect(calibration.canvasSquare == 3840)
        #expect(calibration.maxTheta == 94 && calibration.blendStart == 87 && calibration.blendEnd == 93)
        let lens0 = calibration.lenses[0], lens1 = calibration.lenses[1]
        #expect(lens0.fx == 1047.3 && lens0.fy == 1047.3 && lens0.cx == 1912.9 && lens0.cy == 1918.4)
        #expect(lens1.cx == 1912.9 + 3840 && lens1.cy == 1918.4)
        #expect([lens1.k1, lens1.k2, lens1.k3, lens1.k4, lens1.k5] == [0.06586, -0.01104, 0.009376, -0.006463, 0.0009427])
        #expect(lens0.viewToLens == Mat3([-1, 0, 0, 0, 1, 0, 0, 0, -1]))
        #expect(lens1.viewToLens == Mat3([1, 0, 0, 0, 1, 0, 0, 0, 1]))
        // The same as the rotations of their angles
        for lens in calibration.lenses {
            let byAngles = LensProjection.djiLensRotation(yaw: lens.yaw, pitch: lens.pitch, roll: lens.roll) * LensProjection.djiViewToWorld
            #expect(Approx.equal(try #require(lens.viewToLens), byAngles, tolerance: 1e-12))
        }
    }
}
