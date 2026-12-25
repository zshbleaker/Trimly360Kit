//
//  BlockingReadsTests.swift
//  Trimly360KitTests
//
//  Where blocking work runs, how much of it at once, and what a cancelled task
//  gets, on queues of the tests' own.
//

@_spi(Trimly360Kit) import TrimlyMediaKit
import Foundation
import Synchronization
import Testing
@testable import Trimly360Kit

struct BlockingReadsTests {
    @Test func theWorkRunsOnTheQueue() async throws {
        let reads = BlockingReads(width: 1)
        #expect(try await reads.run { OperationQueue.current === reads.queue && !Thread.isMainThread })
    }

    /// The whole way: from the main actor to the source, for both calls.
    @MainActor
    @Test func aVideoIsReadOnTheLibrarysQueue() async throws {
        let data = PlayableMovie.insta360()
        let file = try TemporaryFile(data, extension: "insv")
        let source = QueueCheckingSource(base: MediaDataSource(data))
        let video = try await SphericalVideo.open(file.url) { _ in source }
        #expect(try await video.loadMotion() != nil)
        #expect(source.counts.withLock { $0.elsewhere } == 0)
        #expect(source.counts.withLock { $0.onQueue } > 0)
    }

    @Test func noMoreAtOnceThanTheWidth() async throws {
        let reads = BlockingReads(width: 2)
        let running = Running()
        try await withThrowingTaskGroup { group in
            for _ in 0..<12 {
                group.addTask {
                    try await reads.run {
                        running.counts.withLock { $0.now += 1; $0.most = max($0.most, $0.now) }
                        Thread.sleep(forTimeInterval: 0.005)
                        running.counts.withLock { $0.now -= 1 }
                    }
                }
            }
            try await group.waitForAll()
        }
        #expect(running.counts.withLock { $0.now } == 0)
        #expect((1...2).contains(running.counts.withLock { $0.most }))
        #expect(BlockingReads.shared.queue.maxConcurrentOperationCount == 2)
    }

    @Test func workCancelledInTheQueueNeverStarts() async throws {
        let reads = BlockingReads(width: 1)
        let gate = GatedSource.Gate()
        gate.close()
        let running = Task { try await reads.run { gate.pass(); return 1 } }
        #expect(try await settles { gate.isWaiting })
        let waiting = Task { try await reads.run { Issue.record("cancelled before its turn") } }
        #expect(try await settles { reads.queue.operationCount == 2 })
        waiting.cancel()
        gate.open()
        await #expect(throws: CancellationError.self) { try await waiting.value }
        #expect(try await running.value == 1)
    }

    /// The work ends, and its result or error is not handed over.
    @Test(arguments: [false, true])
    func workCancelledWhileItRunsEnds(fails: Bool) async throws {
        let reads = BlockingReads(width: 1)
        let gate = GatedSource.Gate()
        gate.close()
        let ended = Flag()
        try await withThrowingTaskGroup { group in
            group.addTask {
                await #expect(throws: CancellationError.self) {
                    try await reads.run {
                        gate.pass()
                        ended.value.store(true, ordering: .relaxed)
                        if fails { throw POSIXError(.EIO) }
                    }
                }
                let hasEnded = ended.value.load(ordering: .relaxed)
                #expect(hasEnded)
            }
            #expect(try await settles { gate.isWaiting })
            group.cancelAll()
            gate.open()
            try await group.waitForAll()
        }
    }
}

// Classes, because Swift 6.3 refuses a task group whose tasks capture a local
// `Mutex` or `Atomic`.

private nonisolated final class Running: Sendable {
    let counts = Mutex((now: 0, most: 0))
}

private nonisolated final class Flag: Sendable {
    let value = Atomic(false)
}

/// Counts the reads that come from the library's queue, and any others.
private nonisolated final class QueueCheckingSource: MediaByteSource {
    let base: MediaDataSource
    let counts = Mutex((onQueue: 0, elsewhere: 0))

    init(base: MediaDataSource) { self.base = base }
    var length: Int64 { base.length }

    func read(at offset: Int64, count: Int) throws -> Data {
        let onQueue = OperationQueue.current === BlockingReads.shared.queue
        counts.withLock { if onQueue { $0.onQueue += 1 } else { $0.elsewhere += 1 } }
        return try base.read(at: offset, count: count)
    }
}
