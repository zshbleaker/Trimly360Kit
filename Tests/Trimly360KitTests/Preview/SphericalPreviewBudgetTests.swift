//
//  SphericalPreviewBudgetTests.swift
//  Trimly360KitTests
//
//  How many lens frames the display-time preview may hold
//  (`SphericalPreviewBudget`): enough for AVPlayer's measured look-ahead at
//  the source's frame rate, within a share of this device's memory — or,
//  when that share cannot hold the look-ahead, none at all (the compositor
//  stitches the item itself instead of missing frames all the time).
//

import Foundation
import Testing
@testable import Trimly360Kit

@Suite("Spherical preview budget")
struct SphericalPreviewBudgetTests {
    private static let gib = 1 << 30
    /// Two 3840² 10-bit 4:2:0 lens frames (an Osmo 360 / X5 8K recording).
    private static let eightKLensPair = 2 * 3840 * 3840 * 3
    /// Two 4096 × 1344 8-bit 4:2:0 track frames (a GoPro MAX).
    private static let maxTrackPair = 2 * 4096 * 1344 * 3 / 2

    private static func frames(covering seconds: Double, at fps: Double) -> Int {
        Int((seconds * fps).rounded(.up))
    }

    @Test("the budget covers the look-ahead at the source's frame rate", arguments: [24.0, 30, 50, 60, 120])
    func coversLookAhead(fps: Double) throws {
        let budget = try #require(SphericalPreviewBudget.make(
            frameCost: Self.maxTrackPair, frameInterval: 1 / fps, ceiling: 2 * Self.gib
        ))
        #expect(budget.maximumCount >= Self.frames(covering: SphericalPreviewBudget.lookAheadSeconds, at: fps) + 2,
                "the measured p95 look-ahead, the frame on screen and the one arriving")
        #expect(budget.maximumCost >= budget.maximumCount * Self.maxTrackPair, "the count is never cut short by the cost")
        #expect(budget.maximumCost <= 2 * Self.gib)
    }

    @Test("an 8K50 recording fits a Mac's share of memory, with less headroom than it would like")
    func eightKOnMac() throws {
        let ceiling = SphericalPreviewBudget.ceiling(.init(physical: 48 * UInt64(Self.gib), available: nil, share: 0.25))
        #expect(ceiling == 2 * Self.gib, "a large Mac is capped")
        let budget = try #require(SphericalPreviewBudget.make(
            frameCost: Self.eightKLensPair, frameInterval: 1.0 / 50, ceiling: ceiling
        ))
        #expect(budget.maximumCount >= 18)
        #expect(budget.maximumCost <= ceiling)
    }

    @Test("when the device's share cannot hold the look-ahead there is no budget: the compositor stitches")
    func tooLargeForDevice() {
        // An 8 GB iPhone's share: 1 GiB holds 12 frames of 8K, 0.24 s at 50 fps.
        let phone = SphericalPreviewBudget.ceiling(.init(physical: 8 * UInt64(Self.gib), available: nil, share: 0.125))
        #expect(phone == Self.gib)
        #expect(SphericalPreviewBudget.make(frameCost: Self.eightKLensPair, frameInterval: 1.0 / 50, ceiling: phone) == nil)
        // The same phone holds 8K30's look-ahead (12 frames) and a GoPro's at 60.
        #expect(SphericalPreviewBudget.make(frameCost: Self.eightKLensPair, frameInterval: 1.0 / 30, ceiling: phone) != nil)
        #expect(SphericalPreviewBudget.make(frameCost: Self.maxTrackPair, frameInterval: 1.0 / 60, ceiling: phone) != nil)
    }

    @Test("what the process may still allocate bounds the share")
    func availableMemoryBounds() {
        let memory = SphericalPreviewBudget.Memory(physical: 12 * UInt64(Self.gib), available: UInt64(Self.gib), share: 0.125)
        #expect(SphericalPreviewBudget.ceiling(memory) == Self.gib / 2, "half of what is left, not 1.5 GiB")
    }

    /// The visionOS simulator says 0 bytes are left.
    @Test("a simulator's 0 is no limit; a device's 0 is nothing left")
    func simulatorHasNoLimit() {
        typealias Memory = SphericalPreviewBudget.Memory
        #expect(Memory.available(reported: 0, isSimulator: true) == nil)
        #expect(Memory.available(reported: 0, isSimulator: false) == 0)
        #expect(Memory.available(reported: 5, isSimulator: true) == 5)
        #expect(Memory.available(reported: 5, isSimulator: false) == 5)
    }

    @Test("small frames keep a few frames of headroom, not unbounded counts")
    func smallFrames() throws {
        let budget = try #require(SphericalPreviewBudget.make(frameCost: 1024, frameInterval: 1.0 / 30, ceiling: 2 * Self.gib))
        #expect(budget.maximumCount <= 64)
        #expect(budget.maximumCount >= Self.frames(covering: SphericalPreviewBudget.lookAheadSeconds, at: 30) + 2)
        #expect(budget.maximumCost == budget.maximumCount * 1024)
    }

    @Test("an unknown or nonsense frame rate is budgeted as 60 fps; a frame of no cost is bounded by count")
    func degenerateInputs() throws {
        let sixty = try #require(SphericalPreviewBudget.make(frameCost: Self.maxTrackPair, frameInterval: 1.0 / 60, ceiling: 2 * Self.gib))
        for interval in [nil, 0, -1, .nan, .infinity] as [Double?] {
            #expect(SphericalPreviewBudget.make(frameCost: Self.maxTrackPair, frameInterval: interval, ceiling: 2 * Self.gib) == sixty,
                    Comment(rawValue: String(describing: interval)))
        }
        let free = try #require(SphericalPreviewBudget.make(frameCost: 0, frameInterval: 1.0 / 30, ceiling: Self.gib))
        #expect(free.maximumCount > 0 && free.maximumCost == Self.gib)
        #expect(SphericalPreviewBudget.make(frameCost: Self.maxTrackPair, frameInterval: 1.0 / 30, ceiling: 0) == nil)
    }
}
