//
//  SphericalFrameQueueTests.swift
//  Trimly360KitTests
//
//  The frames a 360° preview keeps between the compositor's request and the
//  display (`SphericalFrameQueue`): looked up by the time on screen, replaced
//  when composed again, dropped once playback has passed them, and bounded.
//

import Foundation
import Testing
@testable import Trimly360Kit

@Suite("Spherical frame queue")
struct SphericalFrameQueueTests {
    private let frame = 1.0 / 30

    /// Frames 0..<count at 30 fps, each carrying its index.
    private func queue(frames count: Int, maximumCount: Int = 64, maximumCost: Int = 1 << 30) -> SphericalFrameQueue<Int> {
        var queue = SphericalFrameQueue<Int>(maximumCount: maximumCount, maximumCost: maximumCost)
        for index in 0..<count { queue.put(index, at: Double(index) * frame, cost: 1) }
        return queue
    }

    private func times(_ queue: SphericalFrameQueue<Int>) -> [Int] {
        queue.entries.map { Int(($0.seconds / frame).rounded()) }.sorted()
    }

    @Test("the frame on screen is found by its time, to within the tolerance")
    func lookup() {
        var queue = queue(frames: 10)
        #expect(queue.take(at: 3 * frame, rate: 1)?.payload == 3)
        #expect(queue.take(at: 5 * frame + 0.001, rate: 1)?.payload == 5)
        #expect(queue.take(at: 6 * frame + 0.012, rate: 1) == nil, "between two frames is neither")
        #expect(queue.take(at: 99, rate: 1) == nil)
        #expect(queue.take(at: .nan, rate: 1) == nil)
    }

    @Test("playing forward drops what was passed and keeps the look-ahead")
    func forwardPlayback() {
        var queue = queue(frames: 10)
        _ = queue.take(at: 4 * frame, rate: 1)
        #expect(times(queue) == [4, 5, 6, 7, 8, 9], "the frame on screen stays, for a redraw")
        _ = queue.take(at: 5 * frame, rate: 1)
        #expect(times(queue) == [5, 6, 7, 8, 9])
    }

    @Test("a lookup that finds nothing still drops what playback has passed")
    func missDropsWhatWasPassed() {
        var queue = queue(frames: 10)
        #expect(queue.take(at: 4 * frame + 0.012, rate: 1) == nil)
        #expect(times(queue) == [5, 6, 7, 8, 9], "the display is past 4; what is ahead stays")
        #expect(queue.take(at: 50, rate: 1) == nil)
        #expect(queue.isEmpty)
    }

    /// A queue at its budget that holds frames the display went past without
    /// showing: if a miss moved nothing, they would stay "nearest the frame on
    /// screen", every frame composed ahead would be evicted by the next one before
    /// the display reached it, and every lookup would miss, for good.
    @Test("frames the display went past without showing do not wedge the queue")
    func passedFramesDoNotWedge() {
        // At its budget with frames 0…11; frame 0 is on screen.
        var queue = queue(frames: 12, maximumCount: 12)
        _ = queue.take(at: 0, rate: 1)
        // Playback resumes past 1…11, composing 12 frames ahead of the display.
        var found: [Int] = []
        for display in 12..<60 {
            queue.put(display + 12, at: Double(display + 12) * frame, cost: 1)
            if let entry = queue.take(at: Double(display) * frame, rate: 1) { found.append(entry.payload) }
        }
        #expect(found.contains(59), "the display catches up with what is composed: \(found)")
        #expect(times(queue).allSatisfy { $0 >= 59 }, "nothing it went past is kept")
    }

    @Test("pausing keeps the frames composed ahead, for the resume")
    func pauseKeepsLookAhead() {
        var queue = queue(frames: 10)
        _ = queue.take(at: 3 * frame, rate: 1)
        // Paused on frame 3, and it is taken again (a redraw): 4… stay.
        #expect(queue.take(at: 3 * frame, rate: 0)?.payload == 3)
        #expect(times(queue) == [3, 4, 5, 6, 7, 8, 9])
    }

    @Test("playing backward drops the frames above the one on screen")
    func reversePlayback() {
        var queue = SphericalFrameQueue<Int>()
        for index in (0..<10).reversed() { queue.put(index, at: Double(index) * frame, cost: 1) }
        _ = queue.take(at: 6 * frame, rate: -1)
        #expect(times(queue) == [0, 1, 2, 3, 4, 5, 6])
        // Paused after playing backward: the look-ahead is still below.
        _ = queue.take(at: 5 * frame, rate: 0)
        #expect(times(queue) == [0, 1, 2, 3, 4, 5])
    }

    @Test("a frame composed again replaces the one held for its time")
    func recomposedFrameReplaces() throws {
        var queue = queue(frames: 6)
        let first = queue.take(at: 2 * frame, rate: 0)
        let before = try #require(first)
        // A new colour while paused: the frame on screen is composed again.
        queue.put(200, at: 2 * frame, cost: 1)
        let second = queue.take(at: 2 * frame, rate: 0)
        let after = try #require(second)
        #expect(after.payload == 200)
        #expect(after.sequence > before.sequence, "the display sees a new frame")
        #expect(times(queue) == [2, 3, 4, 5], "its look-ahead is still there")
    }

    @Test("a seek leaves nothing of where playback was")
    func seekDropsTheOldLookAhead() {
        var queue = SphericalFrameQueue<Int>()
        for index in 300..<310 { queue.put(index, at: Double(index) * frame, cost: 1) }
        _ = queue.take(at: 300 * frame, rate: 1)
        // Seek back to frame 30: its frames are composed, then shown.
        for index in 30..<36 { queue.put(index, at: Double(index) * frame, cost: 1) }
        #expect(queue.take(at: 30 * frame, rate: 1)?.payload == 30)
        #expect(times(queue) == [30, 31, 32, 33, 34, 35])
    }

    @Test("a faster rate keeps a longer look-ahead")
    func reachFollowsTheRate() {
        var queue = SphericalFrameQueue<Int>()
        for index in 0..<50 { queue.put(index, at: Double(index) * frame, cost: 1) }
        var fast = queue
        _ = queue.take(at: 0, rate: 1)
        _ = fast.take(at: 0, rate: 2)
        // One second at 1× (frame 30 sits on the edge), two at 2×.
        let last = times(queue).last ?? 0
        #expect(last == 29 || last == 30)
        #expect(times(fast).last == 49)
    }

    @Test("over its count, the frame farthest from the one on screen goes")
    func countBudget() {
        var queue = queue(frames: 4, maximumCount: 4)
        _ = queue.take(at: 0, rate: 0)
        queue.put(4, at: 4 * frame, cost: 1)
        #expect(times(queue) == [0, 1, 2, 4], "3 was the farthest; the arrival itself always stays")
    }

    @Test("over its cost, frames go until it fits; before anything was shown, the oldest")
    func costBudget() {
        var queue = SphericalFrameQueue<Int>(maximumCount: 64, maximumCost: 100)
        queue.put(0, at: 0, cost: 40)
        queue.put(1, at: frame, cost: 40)
        queue.put(2, at: 2 * frame, cost: 40)
        #expect(times(queue) == [1, 2])
        #expect(queue.totalCost == 80)
        // One frame larger than the whole budget is still kept: it is the picture.
        queue.put(3, at: 3 * frame, cost: 500)
        #expect(times(queue) == [3])
    }

    @Test("emptied, it starts over")
    func removeAll() {
        var queue = queue(frames: 3)
        _ = queue.take(at: frame, rate: 1)
        queue.removeAll()
        #expect(queue.isEmpty)
        #expect(queue.newest == nil)
        queue.put(7, at: 7 * frame, cost: 1)
        #expect(queue.newest?.payload == 7)
    }

    @Test("a time that is not a number is not kept")
    func nonFiniteTime() {
        var queue = SphericalFrameQueue<Int>()
        queue.put(1, at: .infinity, cost: 1)
        queue.put(2, at: .nan, cost: 1)
        #expect(queue.isEmpty)
    }
}
