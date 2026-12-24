//
//  SphericalDecodeGate.swift
//  Trimly360Kit
//
//  At most `limit` 360° decodes at a time. Each still opens two 3840² HEVC
//  decoders and a supersampled half-float render; a process that is asked for
//  many at once and runs them side by side, such as a thumbnail extension, passes
//  its memory limit and is killed. Waiters go first in, first out; one that is
//  cancelled while it waits leaves the queue without taking a turn.
//

import Foundation

/// Lets only a few pieces of work run at a time, in the order they came.
///
/// Put stills of 360° files through one gate per process: each takes hundreds of
/// megabytes while it is decoded.
public actor SphericalDecodeGate {
    private let limit: Int
    private var running = 0
    private var waiters: [(id: UUID, continuation: CheckedContinuation<Void, any Error>)] = []
    /// Waiters cancelled before they reached the queue.
    private var cancelledEarly: Set<UUID> = []

    /// A gate that lets `limit` pieces of work run at a time, at least one.
    public init(limit: Int = 1) {
        self.limit = max(1, limit)
    }

    /// Callers waiting for a turn.
    var waiting: Int { waiters.count }

    /// Runs `body` once a turn is free. The turn is given back however it ends.
    ///
    /// - Throws: What `body` throws, and `CancellationError` when the task is
    ///   cancelled before it got a turn.
    public nonisolated func withPermit<T>(_ body: () async throws -> T) async throws -> T {
        try await acquire()
        do {
            let value = try await body()
            await release()
            return value
        } catch {
            await release()
            throw error
        }
    }

    /// Waits for a turn; throws `CancellationError` when the caller is
    /// cancelled first. Pair with `release()`.
    func acquire() async throws {
        try Task.checkCancellation()
        if running < limit {
            running += 1
            return
        }
        let id = UUID()
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
                if cancelledEarly.remove(id) != nil {
                    continuation.resume(throwing: CancellationError())
                } else {
                    waiters.append((id, continuation))
                }
            }
        } onCancel: {
            Task { await self.cancel(id) }
        }
    }

    /// Gives a turn back: to the longest waiter, else to the pool.
    func release() {
        if waiters.isEmpty {
            running = max(0, running - 1)
        } else {
            // The turn passes on: `running` stays as it is.
            waiters.removeFirst().continuation.resume()
        }
    }

    private func cancel(_ id: UUID) {
        if let index = waiters.firstIndex(where: { $0.id == id }) {
            waiters.remove(at: index).continuation.resume(throwing: CancellationError())
        } else {
            // Not queued yet. (Or already given its turn, which it keeps; its
            // id then stays here, sixteen bytes that are never asked for.)
            cancelledEarly.insert(id)
        }
    }
}
