//
//  SphericalImmersiveMeshTests.swift
//  Trimly360KitTests
//
//  The sphere an immersed viewer's picture is shown on.
//

import Foundation
import Testing
@testable import Trimly360Kit

@Suite("Spherical immersive mesh")
struct SphericalImmersiveMeshTests {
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
