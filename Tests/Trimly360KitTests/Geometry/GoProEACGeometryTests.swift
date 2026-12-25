//
//  GoProEACGeometryTests.swift
//  Trimly360KitTests
//
//  The EAC layout of GoPro MAX / MAX 2 tracks from their size alone: the
//  geometry table of raw360 docs/gopro-360.md, the face table, the samples
//  of max2-reframe-resolve proto/eac.py and the view axes of both models.
//

import Foundation
import Testing
@testable import Trimly360Kit

@Suite("GoPro EAC geometry")
struct GoProEACGeometryTests {
    private let degree = SphericalMath.degree

    @Test("lays out the faces of the MAX and of the MAX 2, 8 and 10 bit")
    func geometryTable() {
        for (width, height, overlap, half, middle, right) in [
            (4096, 1344, 32, 688, 1376, 2720),
            (5888, 1920, 64, 992, 1984, 3904),
            (5952, 1920, 96, 1008, 2016, 3936),
        ] {
            let geometry = GoProEACGeometry(trackWidth: width, trackHeight: height)
            #expect(GoProEACGeometry.fits(width: width, height: height), "\(width) x \(height)")
            #expect(geometry.face == height && geometry.overlap == overlap && geometry.half == half
                    && geometry.middle == middle && geometry.right == right, "\(width) x \(height)")
            #expect(geometry.right + 2 * geometry.half == width, "the track ends with the right slot")
        }
    }

    @Test("does not fit other track sizes")
    func misfits() {
        for (width, height) in [(3840, 3840), (5760, 2880), (4097, 1344), (4400, 1344), (4095, 1365), (0, 0)] {
            #expect(!GoProEACGeometry.fits(width: width, height: height), "\(width) x \(height)")
        }
    }

    @Test("names the camera and turns the view into its frame by the size of its faces")
    func cameraAndFrame() {
        let max = GoProEACGeometry(trackWidth: 4096, trackHeight: 1344)
        let max2 = GoProEACGeometry(trackWidth: 5952, trackHeight: 1920)
        #expect(max.cameraName == "GoPro MAX")
        #expect(max2.cameraName == "GoPro MAX 2")
        #expect(GoProEACGeometry(trackWidth: 3072, trackHeight: 1008).cameraName == "GoPro")
        #expect(max.viewToCamera == Mat3([1, 0, 0, 0, -1, 0, 0, 0, 1]))
        #expect(max2.viewToCamera == Mat3([1, 0, 0, 0, -1, 0, 0, 0, 1]))
    }

    @Test("has six faces, three per track, each with three orthogonal unit axes")
    func faces() {
        let faces = GoProEACGeometry.faces
        #expect(faces.map { ($0.texture, $0.slot) }.elementsEqual([(0, 0), (0, 1), (0, 2), (1, 0), (1, 1), (1, 2)], by: ==))
        for face in faces {
            // right x down is a unit vector along forward: the three axes are unit and orthogonal
            let cross = Vec3(
                face.right.y * face.down.z - face.right.z * face.down.y,
                face.right.z * face.down.x - face.right.x * face.down.z,
                face.right.x * face.down.y - face.right.y * face.down.x
            )
            #expect(abs(cross.x) + abs(cross.y) + abs(cross.z) == 1, "\(face)")
            #expect(abs((cross * face.forward).sum()) == 1, "\(face)")
        }
    }

    @Test("takes the first two video tracks of equal size when they fit")
    func geometryOfTracks() {
        #expect(GoProEACGeometry.geometry(trackSizes: [(4096, 1344), (4096, 1344)]) == GoProEACGeometry(trackWidth: 4096, trackHeight: 1344))
        #expect(GoProEACGeometry.geometry(trackSizes: [(5952, 1920), (5952, 1920), (100, 100)]) == GoProEACGeometry(trackWidth: 5952, trackHeight: 1920))
        #expect(GoProEACGeometry.geometry(trackSizes: [(3840, 3840), (3840, 3840)]) == nil)
        #expect(GoProEACGeometry.geometry(trackSizes: [(4096, 1344), (4160, 1344)]) == nil)
        #expect(GoProEACGeometry.geometry(trackSizes: [(4096, 1344)]) == nil)
        #expect(GoProEACGeometry.geometry(trackSizes: []) == nil)
    }

    // MARK: - Samples

    // The MAX 2 8-bit layout and the table as is: the vectors max2-reframe-resolve proto/eac.py gives, its pixel
    // centres moved to half pixels
    private let geometry = GoProEACGeometry(trackWidth: 5888, trackHeight: 1920)

    private func direction(_ lonDegrees: Double, _ latDegrees: Double) -> Vec3 {
        SphericalMath.viewDirection(lon: lonDegrees * degree, lat: latDegrees * degree)
    }

    private func expectSamples(_ view: Vec3, _ expected: [(Int, Double, Double, Double)], _ reason: String, sourceLocation: SourceLocation = #_sourceLocation) {
        let samples = geometry.samples(viewToCamera: geometry.viewToCamera, direction: view)
        #expect(samples.count == expected.count, "\(reason): \(samples)", sourceLocation: sourceLocation)
        for (sample, (texture, x, y, weight)) in zip(samples, expected) {
            #expect(sample.texture == texture, Comment(rawValue: reason), sourceLocation: sourceLocation)
            #expect(Approx.equal(sample.x, x, tolerance: 1e-3), "\(reason): x \(sample.x) vs \(x)", sourceLocation: sourceLocation)
            #expect(Approx.equal(sample.y, y, tolerance: 1e-3), "\(reason): y \(sample.y) vs \(y)", sourceLocation: sourceLocation)
            #expect(Approx.equal(sample.weight, weight, tolerance: 1e-6), Comment(rawValue: reason), sourceLocation: sourceLocation)
        }
    }

    @Test("reads the six axes where eac.py reads them")
    func axes() {
        expectSamples(Vec3(0, 0, 1), [(0, 2944.0, 960.0, 1)], "forward")
        expectSamples(Vec3(0, 0, -1), [(1, 2944.0, 960.0, 1)], "backward")
        expectSamples(Vec3(1, 0, 0), [(0, 4864.0, 960.0, 0.5078125), (0, 4928.0, 960.0, 0.4921875)], "right")
        expectSamples(Vec3(-1, 0, 0), [(0, 960.0, 960.0, 0.5078125), (0, 1024.0, 960.0, 0.4921875)], "left")
        expectSamples(Vec3(0, -1, 0), [(1, 4864.0, 960.0, 0.5078125), (1, 4928.0, 960.0, 0.4921875)], "up")
        expectSamples(Vec3(0, 1, 0), [(1, 960.0, 960.0, 0.5078125), (1, 1024.0, 960.0, 0.4921875)], "down")
    }

    @Test("reads directions off the axes where eac.py reads them")
    func offAxes() {
        expectSamples(direction(30, 0), [(0, 3584.0, 960.0, 1)], "30 degrees right of forward")
        expectSamples(direction(0, 20), [(0, 2944.0, 533.333, 1)], "20 degrees above forward")
        expectSamples(Vec3(-cos(2 * degree), 0, sin(2 * degree)), [(0, 1066.667, 960.0, 1)], "2 degrees from left toward the front")
        expectSamples(direction(170, 5), [(1, 3052.304, 746.667, 1)], "longitude 170, latitude 5")
    }

    @Test("gives every direction shares that add up to 1, inside the tracks")
    func everyDirection() {
        var generator = SplitMix64(seed: 18)
        for _ in 0..<2000 {
            let lon = Double.random(in: -180..<180, using: &generator)
            let lat = asin(Double.random(in: -1...1, using: &generator)) / degree
            let samples = geometry.samples(viewToCamera: geometry.viewToCamera, direction: direction(lon, lat))
            #expect(!samples.isEmpty)
            #expect(Approx.equal(samples.reduce(0.0) { $0 + $1.weight }, 1, tolerance: 1e-9))
            for sample in samples {
                #expect((0.5...Double(geometry.trackWidth) - 0.5).contains(sample.x))
                #expect((0.5...Double(geometry.trackHeight) - 0.5).contains(sample.y))
            }
        }
    }

    @Test("a MAX keeps the front face upright, with up on the second track's top face")
    func maxLevelAxes() {
        let max = GoProEACGeometry(trackWidth: 4096, trackHeight: 1344)
        // Camera up is +y in the face table, not -x (the old quarter turn).
        let up = max.samples(viewToCamera: max.viewToCamera, direction: Vec3(0, -1, 0))
        #expect(up.allSatisfy { $0.texture == 1 })
        #expect(up.first.map { $0.x >= Double(max.right) } == true)
        // Forward stays the middle of the front face
        let forward = max.samples(viewToCamera: max.viewToCamera, direction: Vec3(0, 0, 1))
        #expect(forward.count == 1 && forward[0].texture == 0 && forward[0].x == 1376 + 672 && forward[0].y == 672)
    }
}

/// A seeded generator, so the random directions above are the same every run.
nonisolated struct SplitMix64: RandomNumberGenerator {
    private var state: UInt64
    init(seed: UInt64) { state = seed }
    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
}
