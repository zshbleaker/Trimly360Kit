//
//  SphericalDecodeGateTests.swift
//  Trimly360KitTests
//
//  What keeps a thumbnail extension inside its memory: one 360° decode at a time,
//  however many icons are asked for at once, and a capped bitmap however large the
//  icon.
//

import CoreGraphics
import Foundation
import Testing
@testable import Trimly360Kit

@Suite("Spherical decode gate")
struct SphericalThumbnailGateTests {
    /// How many bodies run at once, at most.
    private actor Occupancy {
        private(set) var current = 0
        private(set) var peak = 0
        private(set) var finished = 0
        func enter() { current += 1; peak = max(peak, current) }
        func leave() { current -= 1; finished += 1 }
    }

    @Test("a gate of one runs one body at a time and every caller gets its turn")
    func oneAtATime() async throws {
        let gate = SphericalDecodeGate(limit: 1)
        let occupancy = Occupancy()
        try await withThrowingTaskGroup(of: Void.self) { group in
            for _ in 0..<8 {
                group.addTask {
                    try await gate.withPermit {
                        await occupancy.enter()
                        try await Task.sleep(for: .milliseconds(5))
                        await occupancy.leave()
                    }
                }
            }
            try await group.waitForAll()
        }
        #expect(await occupancy.peak == 1)
        #expect(await occupancy.finished == 8)
    }

    @Test("a caller cancelled while it waits leaves the queue, and the permit still passes on")
    func cancelledWaiterLeaves() async throws {
        let gate = SphericalDecodeGate(limit: 1)
        try await gate.acquire()
        let waiter = Task { try await gate.withPermit { 1 } }
        // Let it queue, then give up on it.
        while await gate.waiting == 0 { await Task.yield() }
        waiter.cancel()
        await #expect(throws: CancellationError.self) { try await waiter.value }
        #expect(await gate.waiting == 0)
        await gate.release()
        // The released permit is free again, not handed to the cancelled caller.
        #expect(try await gate.withPermit { 2 } == 2)
    }

    @Test("a body that throws still gives its permit back")
    func throwingBodyReleases() async throws {
        struct Failure: Error {}
        let gate = SphericalDecodeGate(limit: 1)
        await #expect(throws: Failure.self) { try await gate.withPermit { throw Failure() } }
        #expect(try await gate.withPermit { 3 } == 3)
    }

    @Test("an icon's bitmap is capped, its shape and point size kept")
    func iconBitmapIsCapped() {
        let small = SphericalStillComposition.thumbnailSize(fitting: CGSize(width: 256, height: 256), scale: 2)
        #expect(small.points == CGSize(width: 256, height: 144))
        #expect(small.pixels == CGSize(width: 512, height: 288))
        // A large preview: 1024 pt at 2× would be 2048 px.
        let large = SphericalStillComposition.thumbnailSize(fitting: CGSize(width: 1024, height: 1024), scale: 2)
        #expect(large.points == CGSize(width: 1024, height: 576))
        #expect(large.pixels.width == CGFloat(SphericalStillComposition.maximumThumbnailPixels))
        #expect(abs(large.pixels.width / large.pixels.height - 16.0 / 9) < 0.01)
    }
}
