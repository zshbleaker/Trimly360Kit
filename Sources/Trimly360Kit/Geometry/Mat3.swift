//
//  Mat3.swift
//  Trimly360Kit
//
//  The 3 × 3 matrix every rotation of the library is given as. A type of its own
//  rather than simd's: row-major, as the conventions of `SphericalMath` have it,
//  and Codable, because a stored calibration holds one.
//

import Foundation
import simd

/// A 3 × 3 matrix, row-major, for column vectors: `m.apply(v)` is `m · v`, and
/// `(a * b).apply(v)` is `a.apply(b.apply(v))`.
///
/// Most matrices of the library are rotations, whose inverse is
/// ``transposed``. Those into a GoPro's face-table frame also mirror the y axis
/// (determinant −1): they have no quaternion.
public nonisolated struct Mat3: Hashable, Codable, Sendable {
    var m00, m01, m02: Double
    var m10, m11, m12: Double
    var m20, m21, m22: Double

    /// The nine values, row-major.
    init(_ values: [Double]) {
        precondition(values.count == 9, "a 3 × 3 matrix has nine values")
        m00 = values[0]; m01 = values[1]; m02 = values[2]
        m10 = values[3]; m11 = values[4]; m12 = values[5]
        m20 = values[6]; m21 = values[7]; m22 = values[8]
    }

    /// The matrix whose rows are the three vectors, top to bottom.
    public init(rows r0: Vec3, _ r1: Vec3, _ r2: Vec3) {
        self.init([r0.x, r0.y, r0.z, r1.x, r1.y, r1.z, r2.x, r2.y, r2.z])
    }

    /// The matrix whose columns are `a`, `b` and `c`.
    init(columns a: Vec3, _ b: Vec3, _ c: Vec3) {
        self.init([a.x, b.x, c.x, a.y, b.y, c.y, a.z, b.z, c.z])
    }

    /// The matrix that changes nothing.
    public static let identity = Mat3([1, 0, 0, 0, 1, 0, 0, 0, 1])

    /// The nine values, row-major.
    var values: [Double] { [m00, m01, m02, m10, m11, m12, m20, m21, m22] }

    func at(_ row: Int, _ column: Int) -> Double { values[row * 3 + column] }

    /// The row `index`: 0, 1 or 2 from the top.
    public func row(_ index: Int) -> Vec3 {
        switch index {
        case 0: Vec3(m00, m01, m02)
        case 1: Vec3(m10, m11, m12)
        default: Vec3(m20, m21, m22)
        }
    }

    func column(_ index: Int) -> Vec3 {
        switch index {
        case 0: Vec3(m00, m10, m20)
        case 1: Vec3(m01, m11, m21)
        default: Vec3(m02, m12, m22)
        }
    }

    /// The matrix with rows and columns exchanged: the inverse of a rotation,
    /// also of a mirrored one.
    public var transposed: Mat3 { Mat3(columns: row(0), row(1), row(2)) }

    var determinant: Double {
        m00 * (m11 * m22 - m12 * m21) - m01 * (m10 * m22 - m12 * m20) + m02 * (m10 * m21 - m11 * m20)
    }

    /// `self · v`, `v` a column vector.
    public func apply(_ v: Vec3) -> Vec3 {
        Vec3(
            m00 * v.x + m01 * v.y + m02 * v.z,
            m10 * v.x + m11 * v.y + m12 * v.z,
            m20 * v.x + m21 * v.y + m22 * v.z
        )
    }

    /// The matrix product `a · b`: `b` is applied first.
    public static func * (a: Mat3, b: Mat3) -> Mat3 {
        Mat3(rows: a.row(0).applied(to: b), a.row(1).applied(to: b), a.row(2).applied(to: b))
    }

    static func * (m: Mat3, v: Vec3) -> Vec3 { m.apply(v) }

    /// Rotation about the x axis by `radians`, taking +y towards +z.
    public static func rotationX(_ radians: Double) -> Mat3 {
        let c = cos(radians), s = sin(radians)
        return Mat3([1, 0, 0, 0, c, -s, 0, s, c])
    }

    /// Rotation about the y axis by `radians`, taking +z towards +x.
    public static func rotationY(_ radians: Double) -> Mat3 {
        let c = cos(radians), s = sin(radians)
        return Mat3([c, 0, s, 0, 1, 0, -s, 0, c])
    }

    /// Rotation about the z axis by `radians`.
    static func rotationZ(_ radians: Double) -> Mat3 {
        let c = cos(radians), s = sin(radians)
        return Mat3([c, -s, 0, s, c, 0, 0, 0, 1])
    }

    /// The rotation matrix of the Hamilton quaternion (w, x, y, z), normalized
    /// first; nil for a quaternion too short to have a direction.
    static func quaternion(w: Double, x: Double, y: Double, z: Double) -> Mat3? {
        let norm = (w * w + x * x + y * y + z * z).squareRoot()
        guard norm.isFinite, norm >= 1e-9 else { return nil }
        let (qw, qx, qy, qz) = (w / norm, x / norm, y / norm, z / norm)
        return Mat3([
            1 - 2 * (qy * qy + qz * qz), 2 * (qx * qy - qz * qw), 2 * (qx * qz + qy * qw),
            2 * (qx * qy + qz * qw), 1 - 2 * (qx * qx + qz * qz), 2 * (qy * qz - qx * qw),
            2 * (qx * qz - qy * qw), 2 * (qy * qz + qx * qw), 1 - 2 * (qx * qx + qy * qy),
        ])
    }
}

nonisolated extension Mat3 {
    /// The rotation matrix of the unit quaternion `q`.
    init(_ q: simd_quatd) {
        self = Mat3.quaternion(w: q.real, x: q.imag.x, y: q.imag.y, z: q.imag.z) ?? .identity
    }

    /// The quaternion of this matrix, a proper rotation.
    var rotationQuaternion: simd_quatd {
        simd_normalize(simd_quatd(simd_double3x3(columns: (column(0), column(1), column(2)))))
    }
}

nonisolated extension SIMD3 where Scalar == Double {
    /// This row vector times `m`: one row of a matrix product.
    fileprivate func applied(to m: Mat3) -> Vec3 {
        Vec3(
            x * m.m00 + y * m.m10 + z * m.m20,
            x * m.m01 + y * m.m11 + z * m.m21,
            x * m.m02 + y * m.m12 + z * m.m22
        )
    }
}
