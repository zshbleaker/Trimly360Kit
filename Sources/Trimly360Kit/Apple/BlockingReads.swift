//
//  BlockingReads.swift
//  Trimly360Kit
//
//  Where the library's own file reads run. A read that waits for a disk or a
//  mounted server must not hold the main thread or one of the few threads of
//  Swift's cooperative pool, so it goes to an operation queue, a few at a time.
//

import Foundation
import Synchronization

/// A queue for work that blocks, and the way to it from async code.
nonisolated struct BlockingReads: Sendable {
    /// The queue of ``SphericalVideo``. Two at a time: a long telemetry read
    /// does not hold up the next file, and many files at once do not start as
    /// many threads.
    static let shared = BlockingReads(width: 2)

    let queue: OperationQueue

    init(width: Int) {
        queue = OperationQueue()
        queue.name = "Trimly360Kit.reads"
        queue.maxConcurrentOperationCount = width
        queue.qualityOfService = .userInitiated
    }

    /// Runs `work` on the queue and waits for it without blocking a thread.
    ///
    /// Cancelling the task gives a `CancellationError` instead of the result.
    /// It is looked at before the work is queued, when its turn comes and when
    /// it is done. Work that has begun is not interrupted, and this returns only
    /// after it has ended.
    func run<Value: Sendable>(_ work: @escaping @Sendable () throws -> Value) async throws -> Value {
        try Task.checkCancellation()
        let cancelled = Flag()
        let result: Result<Value, any Error> = await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                queue.addOperation {
                    continuation.resume(returning: Result {
                        if cancelled.isSet { throw CancellationError() }
                        return try work()
                    })
                }
            }
        } onCancel: {
            cancelled.set()
        }
        try Task.checkCancellation()
        return try result.get()
    }

    /// Tells the queue's thread, which has no task, that the task was cancelled.
    private final class Flag: Sendable {
        private let value = Atomic(false)
        var isSet: Bool { value.load(ordering: .relaxed) }
        func set() { value.store(true, ordering: .relaxed) }
    }
}
