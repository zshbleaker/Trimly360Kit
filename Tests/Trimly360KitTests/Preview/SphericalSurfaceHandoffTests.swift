//
//  SphericalSurfaceHandoffTests.swift
//  Trimly360KitTests
//
//  Two player surfaces can hold the same player for a moment: when a window
//  swaps its layout, the outgoing surface is still there while the new one
//  attaches. Only one of them draws the 360° picture.
//

import Foundation
import Testing
@testable import Trimly360Kit

@MainActor
@Suite("Spherical surface handoff")
struct SphericalSurfaceHandoffTests {
    @Test("the newest surface draws; when it leaves, one still attached takes over and is given the paused frame")
    func displayFallsBackToAStillAttachedSurface() {
        let frames = SphericalPreviewFrames()
        let modeChanges = HandoffCounter()
        frames.setModeObserver { modeChanges.increment() }
        let outgoing = NSObject()
        let incoming = NSObject()

        frames.attachDisplay(owner: outgoing, onActivity: {})
        #expect(modeChanges.value == 1)
        frames.attachDisplay(owner: incoming, onActivity: {})
        #expect(frames.isDisplay(incoming))
        #expect(!frames.isDisplay(outgoing))
        #expect(modeChanges.value == 2, "the frame on screen was composed for the other surface")

        // A surface that is not drawing cannot mark the picture as its own
        frames.notePresenting(true, by: outgoing)
        #expect(!frames.isPresenting)
        frames.notePresenting(true, by: incoming)
        #expect(frames.isPresenting)

        // The drawing surface leaves first: the one still attached draws from now on
        frames.detachDisplay(owner: incoming)
        #expect(frames.defersToDisplay)
        #expect(frames.isDisplay(outgoing))
        #expect(!frames.isPresenting, "what the departed surface drew is gone with it")
        #expect(modeChanges.value == 3)

        frames.detachDisplay(owner: outgoing)
        #expect(!frames.defersToDisplay)
        #expect(modeChanges.value == 4)
    }
}

private nonisolated final class HandoffCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0
    var value: Int {
        lock.lock()
        defer { lock.unlock() }
        return count
    }
    func increment() {
        lock.lock()
        count += 1
        lock.unlock()
    }
}
