//
//  SphericalPreviewPremiseTests.swift
//  Trimly360KitTests
//
//  The display-time preview rests on behaviour AVFoundation does not
//  promise. The two whose breaking would leave a black or frozen
//  picture are checked as the preview runs, and breaking either falls back
//  to the compositor stitching every frame — the path that needs no premise:
//  - a deferred request's placeholder comes back from the item's video
//    output recognizably (its mark, or failing that, the very buffer);
//  - the frames the surface needs are there when it shows them: a player
//    that keeps showing placeholders with no lens frames behind them for a
//    second is not drawing, it is frozen.
//

import AVFoundation
import CoreImage
import CoreVideo
import Foundation
import Testing
@testable import Trimly360Kit

@Suite("Spherical preview premises")
struct SphericalPreviewPremiseTests {
    private let surface = NSObject()

    private func recipe() -> SphericalFrameRecipe {
        SphericalFrameRecipe(
            parameters: SphericalKernelParameters(layout: .equirectangular(.full)),
            viewportTangentScale: 1,
            configuration: .sdr(context: CIContext())
        )
    }

    private func buffer() throws -> CVPixelBuffer {
        var made: CVPixelBuffer?
        let attributes = [kCVPixelBufferIOSurfacePropertiesKey as String: [String: Int]()] as CFDictionary
        try #require(CVPixelBufferCreate(nil, 64, 32, kCVPixelFormatType_32BGRA, attributes, &made) == kCVReturnSuccess)
        return try #require(made)
    }

    private func frame(_ seconds: Double, _ lens: CVPixelBuffer) -> SphericalPreviewFrames.Frame {
        SphericalPreviewFrames.Frame(seconds: seconds, lenses: [lens], recipe: recipe(), frameInterval: 1.0 / 30)
    }

    // MARK: - The placeholder comes back recognizably

    @Test("a placeholder that lost its mark on the way is still known by identity")
    func placeholderByIdentity() throws {
        let frames = SphericalPreviewFrames(now: { 0 }) // no surface refreshes here
        let placeholder = try buffer()
        SphericalPreviewFrames.markPlaceholder(placeholder)
        frames.registerPlaceholder(placeholder)
        CVBufferRemoveAllAttachments(placeholder)
        #expect(!SphericalPreviewFrames.isPlaceholder(placeholder))
        #expect(frames.isPlaceholder(placeholder))
        #expect(!frames.isPlaceholder(try buffer()))
    }

    @Test("a deferred time coming back as an unrecognizable frame stops the deferral for good")
    func unrecognizedPlaceholderFallsBack() throws {
        let frames = SphericalPreviewFrames(now: { 0 }) // no surface refreshes here
        frames.attachDisplay(owner: surface, onActivity: {})
        let modeChanges = Counter()
        frames.setModeObserver { modeChanges.increment() }
        let lens = try buffer()
        #expect(frames.put(frame(0, lens)))
        #expect(frames.defersToDisplay)

        // The output handed back something that is neither marked nor the
        // placeholder for a time the compositor deferred: the surface could
        // not tell it from a stitched picture, and would show black.
        frames.noteComposedFrame(at: 0)
        #expect(!frames.defersToDisplay)
        #expect(modeChanges.value == 1, "a paused frame is composed again, stitched")
        #expect(!frames.put(frame(1.0 / 30, lens)))
        frames.noteRefresh(by: surface)
        frames.detachDisplay(owner: surface)
        frames.attachDisplay(owner: surface, onActivity: {})
        #expect(!frames.put(frame(2.0 / 30, lens)), "not even for a new surface")
    }

    @Test("a stitched frame for a time the compositor stitched is not a broken premise")
    func stitchedTimeIsFine() throws {
        let clock = TestClock()
        let frames = SphericalPreviewFrames(now: clock.read)
        frames.attachDisplay(owner: surface, onActivity: {})
        let lens = try buffer()
        #expect(frames.put(frame(0, lens)))
        // The surface stopped refreshing: time 0 is composed again (a paused
        // recompose) and this time declined, so the compositor stitched it.
        clock.advance(SphericalPreviewFrames.livenessTimeout * 2)
        #expect(!frames.put(frame(0, lens)))
        frames.noteComposedFrame(at: 0)
        frames.noteComposedFrame(at: 5)
        frames.noteRefresh(by: surface)
        #expect(frames.defersToDisplay)
        #expect(frames.put(frame(1.0 / 30, lens)))
    }

    // MARK: - The frames are there when shown

    @Test("a second of playing placeholders with no lens frames falls back until the next item")
    func sustainedMissesFallBack() throws {
        let clock = TestClock()
        let frames = SphericalPreviewFrames(now: clock.read)
        frames.attachDisplay(owner: surface, onActivity: {})
        let lens = try buffer()
        #expect(frames.put(frame(0, lens)))
        #expect(frames.take(at: 0, rate: 1) != nil)

        var time = 0.0
        while time < SphericalPreviewFrames.missFallbackSeconds - 0.1 {
            time += 1.0 / 30
            clock.advance(1.0 / 30)
            frames.noteMissingLensFrames(rate: 1)
        }
        #expect(frames.defersToDisplay, "short of the limit: a miss streak is not yet a freeze")
        clock.advance(0.2)
        frames.noteMissingLensFrames(rate: 1)
        #expect(!frames.defersToDisplay, "frozen: the compositor stitches")
        #expect(!frames.put(frame(2, lens)))

        frames.noteItemChanged()
        frames.noteRefresh(by: surface)
        #expect(frames.defersToDisplay, "a new item gets a new chance")
        #expect(frames.put(frame(0, lens)))
    }

    @Test("misses between frames that were there, or while paused, are not a freeze")
    func interleavedMissesStay() throws {
        let clock = TestClock()
        let frames = SphericalPreviewFrames(now: clock.read)
        frames.attachDisplay(owner: surface, onActivity: {})
        let lens = try buffer()
        for step in 0..<90 {
            let seconds = Double(step) / 30
            clock.advance(1.0 / 30)
            if step.isMultiple(of: 3) {
                #expect(frames.put(frame(seconds, lens)))
                #expect(frames.take(at: seconds, rate: 1) != nil)
            } else {
                frames.noteMissingLensFrames(rate: 1)
            }
        }
        clock.advance(5)
        frames.noteMissingLensFrames(rate: 0)
        #expect(frames.defersToDisplay)
    }
}

private nonisolated final class Counter: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0
    var value: Int { lock.withLock { count } }
    func increment() { lock.withLock { count += 1 } }
}

private nonisolated final class TestClock: @unchecked Sendable {
    private let lock = NSLock()
    private var seconds = 1_000.0

    var read: @Sendable () -> Double {
        { [self] in lock.withLock { seconds } }
    }

    func advance(_ delta: Double) {
        lock.withLock { seconds += delta }
    }
}
