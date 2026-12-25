//
//  SphericalTestSupport.swift
//  Trimly360KitTests
//
//  Shared helpers of the tests: a byte source over memory that
//  records every read (the probes must read only the head and the tail of a
//  file, so the tests count and size the reads), and tolerant comparisons.
//

@_spi(Trimly360Kit) import TrimlyMediaKit
import Foundation
import Testing
@testable import Trimly360Kit

/// Reads a file as a local file or an HTTP server answering range requests
/// does: fewer bytes at the end, none past it. Records each read.
nonisolated final class RecordingByteSource: MediaByteSource, @unchecked Sendable {
    let data: Data
    private let lock = NSLock()
    private var recorded: [(offset: Int64, count: Int)] = []

    init(_ data: Data) { self.data = data }

    var length: Int64 { Int64(data.count) }

    var reads: [(offset: Int64, count: Int)] {
        lock.lock(); defer { lock.unlock() }
        return recorded
    }

    /// Every byte that was read, reads overlapping or not, summed.
    var bytesRead: Int {
        reads.reduce(0) { $0 + $1.count }
    }

    func read(at offset: Int64, count: Int) throws -> Data {
        lock.lock()
        recorded.append((offset, count))
        lock.unlock()
        guard offset >= 0, offset < Int64(data.count), count > 0 else { return Data() }
        let start = Int(offset)
        let end = start + min(count, data.count - start)
        return data.subdata(in: start..<end)
    }
}

/// Counts the batched reads a reader makes, and how many ranges each asks for.
nonisolated final class BatchRecordingSource: MediaByteSource, @unchecked Sendable {
    private let base: MediaDataSource
    private let lock = NSLock()
    private var recorded: [Int] = []

    init(_ data: Data) { base = MediaDataSource(data) }
    var length: Int64 { base.length }
    var batches: [Int] { lock.withLock { recorded } }

    func read(at offset: Int64, count: Int) throws -> Data {
        try base.read(at: offset, count: count)
    }

    func read(_ ranges: [Range<Int64>]) throws -> [Data] {
        lock.withLock { recorded.append(ranges.count) }
        return try ranges.map { try base.read(at: $0.lowerBound, count: Int($0.count)) }
    }
}

nonisolated enum Approx {
    static func equal(_ a: Double, _ b: Double, tolerance: Double) -> Bool {
        abs(a - b) <= tolerance
    }

    static func equal(_ a: Vec3, _ b: Vec3, tolerance: Double) -> Bool {
        abs(a.x - b.x) <= tolerance && abs(a.y - b.y) <= tolerance && abs(a.z - b.z) <= tolerance
    }

    static func equal(_ a: Mat3, _ b: Mat3, tolerance: Double) -> Bool {
        zip(a.values, b.values).allSatisfy { abs($0 - $1) <= tolerance }
    }

    static func equal(_ a: [Double], _ b: [Double], tolerance: Double) -> Bool {
        a.count == b.count && zip(a, b).allSatisfy { abs($0 - $1) <= tolerance }
    }
}

extension SphericalView {
    /// Front, right, back, left, level, at 100°: views that together see all
    /// round, as test data.
    static let fourDirections: [SphericalView] = [0.0, 90, 180, -90].map {
        SphericalView(yawDegrees: $0, pitchDegrees: 0, fovDegrees: 100)
    }
}
