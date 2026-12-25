//
//  GatedSource.swift
//  Trimly360KitTests
//
//  A byte source whose reads can be made to wait or to fail, for what happens
//  around a read that is under way.
//

@_spi(Trimly360Kit) import TrimlyMediaKit
import Foundation
import Synchronization
import Testing
@testable import Trimly360Kit

/// Passes the reads of another source through a gate the test opens and closes.
nonisolated final class GatedSource: MediaByteSource {
    /// Blocks the threads that pass while it is closed.
    final class Gate: Sendable {
        private struct State {
            var isClosed = false
            var waiting = 0
            var failures = 0
            var error: (any Error)?
        }

        private let state = Mutex(State())

        /// Whether a thread waits at the gate.
        var isWaiting: Bool { state.withLock { $0.waiting > 0 } }
        /// How many reads behind the gate have failed.
        var failures: Int { state.withLock { $0.failures } }
        /// What every read throws from now on.
        var error: (any Error)? {
            get { state.withLock { $0.error } }
            set { state.withLock { $0.error = newValue } }
        }

        func close() { state.withLock { $0.isClosed = true } }
        func open() { state.withLock { $0.isClosed = false } }
        func countFailure() { state.withLock { $0.failures += 1 } }

        /// Waits until the gate is open.
        func pass() {
            state.withLock { $0.waiting += 1 }
            while state.withLock({ $0.isClosed }) { Thread.sleep(forTimeInterval: 0.001) }
            state.withLock { $0.waiting -= 1 }
        }
    }

    private let base: any MediaByteSource
    private let gate: Gate

    init(_ base: any MediaByteSource, gate: Gate) {
        self.base = base
        self.gate = gate
    }

    convenience init(_ data: Data) { self.init(MediaDataSource(data), gate: Gate()) }

    var length: Int64 { base.length }
    var isWaiting: Bool { gate.isWaiting }
    func close() { gate.close() }
    func open() { gate.open() }
    func fail(with error: any Error) { gate.error = error }

    func read(at offset: Int64, count: Int) throws -> Data {
        gate.pass()
        do {
            if let error = gate.error { throw error }
            return try base.read(at: offset, count: count)
        } catch {
            gate.countFailure()
            throw error
        }
    }
}

/// Whether `condition` becomes true: what a thread of a queue still does after it
/// has handed over its result has no moment to wait for.
nonisolated func settles(_ condition: () throws -> Bool) async throws -> Bool {
    for _ in 0..<2000 {
        if try condition() { return true }
        try await Task.sleep(for: .milliseconds(5))
    }
    return try condition()
}
