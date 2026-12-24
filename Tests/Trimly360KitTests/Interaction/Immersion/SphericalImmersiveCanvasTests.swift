//
//  SphericalImmersiveCanvasTests.swift
//  Trimly360KitTests
//
//  The size the whole sphere is drawn at, and the mesh it is shown on.
//

import Foundation
import Testing
@testable import Trimly360Kit

@Suite("Spherical immersive canvas")
struct SphericalImmersiveCanvasTests {
    @Test("No larger than the source resolves, 2:1, and capped")
    func opensAtTheSourcesResolution() {
        // A 5.7K equirect file, an 8K dual fisheye, and one that says nothing.
        #expect(SphericalImmersiveCanvas(sourcePixelsPerRadian: 3000 / (2 * .pi)).size == .init(width: 3072, height: 1536))
        #expect(SphericalImmersiveCanvas(sourcePixelsPerRadian: 7680 / (2 * .pi)).size == .init(width: 5760, height: 2880))
        #expect(SphericalImmersiveCanvas(sourcePixelsPerRadian: 0).size == .init(width: 3840, height: 1920))
        #expect(SphericalImmersiveCanvas(sourcePixelsPerRadian: .nan).size == .init(width: 3840, height: 1920))
        #expect(SphericalImmersiveCanvas(sourcePixelsPerRadian: 100).size == .init(width: 2048, height: 1024))
    }

    @Test("A sphere the compositor stitches ahead is as large as its look-ahead fits, down to the smallest")
    func composedSizeFitsMemory() {
        let eightK = 6570 / (2 * Double.pi)
        func width(_ source: Double = eightK, bytes: Int = 4, megabytes: Int) -> Int {
            let size = SphericalImmersiveCanvas.composed(
                sourcePixelsPerRadian: source, bytesPerPixel: bytes, frameInterval: 1 / 50, memoryCeiling: megabytes * 1_000_000
            )
            #expect(size.height * 2 == size.width)
            return size.width
        }
        // 18 frames of 3840 × 1920 at 50 fps: 531 MB, twice that in half-float.
        #expect(width(megabytes: 1500) == 3840)
        #expect(width(megabytes: 540) == 3840)
        #expect(width(megabytes: 520) == 3072)
        #expect(width(bytes: 8, megabytes: 1500) == 3840)
        #expect(width(bytes: 8, megabytes: 1000) == 3072)
        #expect(width(megabytes: 0) == 2048)
        // Never more than the source resolves.
        #expect(width(2500 / (2 * .pi), megabytes: 1500) == 2560)
    }

    @Test("Draws that cannot keep up with the frames shrink it, once per run of slow draws")
    func shrinksWhenTooSlow() {
        var canvas = SphericalImmersiveCanvas(sourcePixelsPerRadian: 7680 / (2 * .pi))
        let changes = (0...SphericalImmersiveCanvas.patience).map { _ in
            canvas.noteDraw(seconds: 0.05, frameInterval: 1 / 30)
        }
        // On the last of the run, which then starts over at the new size.
        #expect(changes.firstIndex(of: true) == SphericalImmersiveCanvas.patience - 1)
        #expect(changes.count { $0 } == 1)
        #expect(canvas.size.width == 4608)
    }

    @Test("A slow draw now and then, or a paused redraw, changes nothing")
    func toleratesHitches() {
        var canvas = SphericalImmersiveCanvas(sourcePixelsPerRadian: 7680 / (2 * .pi))
        for index in 0..<400 {
            _ = canvas.noteDraw(seconds: index % 5 == 0 ? 0.05 : 0.01, frameInterval: 1 / 30)
            _ = canvas.noteDraw(seconds: 1, frameInterval: nil)
        }
        #expect(canvas.size.width == 5760)
    }

    @Test("It stops shrinking at the floor")
    func floor() {
        var canvas = SphericalImmersiveCanvas(sourcePixelsPerRadian: 7680 / (2 * .pi))
        for _ in 0..<2000 { _ = canvas.noteDraw(seconds: 1, frameInterval: 1 / 60) }
        #expect(canvas.size == .init(width: 2048, height: 1024))
    }

    @Test("The mesh faces in, and each vertex carries the picture's own longitude and latitude")
    func meshFacesIn() {
        let mesh = SphericalImmersiveMesh(columns: 32, rows: 16)
        #expect(mesh.positions.count == 33 * 17)
        #expect(mesh.indices.count == 32 * 16 * 6)
        for triangle in stride(from: 0, to: mesh.indices.count, by: 3) {
            let a = SIMD3<Double>(mesh.positions[Int(mesh.indices[triangle])])
            let b = SIMD3<Double>(mesh.positions[Int(mesh.indices[triangle + 1])])
            let c = SIMD3<Double>(mesh.positions[Int(mesh.indices[triangle + 2])])
            let u = b - a, v = c - a
            let normal = SIMD3(u.y * v.z - u.z * v.y, u.z * v.x - u.x * v.z, u.x * v.y - u.y * v.x)
            // Counter-clockwise from the centre; a triangle collapsed at a pole has no side.
            #expect((normal * (a + b + c)).sum() <= 1e-6)
        }
        // The middle of the picture is straight ahead, its top overhead, its
        // right quarter to the right; texture v runs up.
        let look = SphericalImmersiveLook(facing: .front)
        for (position, uv) in zip(mesh.positions, mesh.textureCoordinates) {
            let expected = look.direction(ofContentAt: (Double(uv.x) * 2 - 1) * .pi, latitude: (Double(uv.y) - 0.5) * .pi)
            let d = expected - SIMD3<Double>(position)
            #expect((d * d).sum() < 1e-10)
        }
    }
}
