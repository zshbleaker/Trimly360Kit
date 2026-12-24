//
//  SphericalPreviewLivenessTests.swift
//  Trimly360KitTests
//
//  The display-time preview defers a frame to the surface only while that
//  surface is actually refreshing. A window that is occluded or minimized on
//  macOS stops its display link without detaching the surface, and frames copied
//  into the queue would be for nobody. The deferral lapses once frames have
//  arrived for `SphericalPreviewFrames.livenessTimeout` without the surface
//  refreshing, and comes back with its next refresh. And a frame the device
//  cannot budget the look-ahead of is stitched by the compositor
//  (`SphericalPreviewBudget`).
//

import AVFoundation
import CoreImage
import CoreVideo
import Foundation
import QuartzCore
import Testing
@testable import Trimly360Kit

@Suite("Spherical preview liveness")
@MainActor
struct SphericalPreviewLivenessTests {
    private let surface = NSObject()

    private func recipe() -> SphericalFrameRecipe {
        SphericalFrameRecipe(
            parameters: SphericalKernelParameters(layout: .equirectangular(.full)),
            viewportTangentScale: 1,
            configuration: .sdr(context: CIContext())
        )
    }

    private func lens(width: Int = 64, height: Int = 32) throws -> CVPixelBuffer {
        var made: CVPixelBuffer?
        let attributes = [kCVPixelBufferIOSurfacePropertiesKey as String: [String: Int]()] as CFDictionary
        try #require(CVPixelBufferCreate(nil, width, height, kCVPixelFormatType_32BGRA, attributes, &made) == kCVReturnSuccess)
        return try #require(made)
    }

    private func frame(_ seconds: Double, _ lens: CVPixelBuffer, interval: Double? = nil) -> SphericalPreviewFrames.Frame {
        SphericalPreviewFrames.Frame(seconds: seconds, lenses: [lens], recipe: recipe(), frameInterval: interval)
    }

    @Test("frames stop being deferred to a surface that stopped refreshing, and are again at its next refresh")
    func lapsesAndRecovers() throws {
        let clock = TestClock()
        let frames = SphericalPreviewFrames(now: clock.read)
        frames.attachDisplay(owner: surface, onActivity: {})
        let lens = try lens()

        #expect(frames.put(frame(0, lens)))
        clock.advance(SphericalPreviewFrames.livenessTimeout / 2)
        #expect(frames.put(frame(1.0 / 30, lens)), "within the grace, the surface may still be on its way")
        clock.advance(SphericalPreviewFrames.livenessTimeout)
        #expect(!frames.put(frame(2.0 / 30, lens)), "no refresh for the whole grace: the compositor stitches")
        #expect(frames.retainedFrames.count == 2, "and nothing more is copied")

        // Another surface's refresh is not this one's
        frames.noteRefresh(by: NSObject())
        #expect(!frames.put(frame(3.0 / 30, lens)))

        frames.noteRefresh(by: surface)
        #expect(frames.put(frame(4.0 / 30, lens)), "the surface is back: deferral resumes at once")
    }

    @Test("a surface that parked its refreshes with nothing to do is not stale when a frame finally arrives")
    func idleSurfaceIsNotStale() throws {
        let clock = TestClock()
        let frames = SphericalPreviewFrames(now: clock.read)
        frames.attachDisplay(owner: surface, onActivity: {})
        let lens = try lens()
        #expect(frames.put(frame(0, lens)))
        frames.noteRefresh(by: surface)
        // Paused for a minute: the display link parked, nothing arrived.
        clock.advance(60)
        #expect(frames.put(frame(5, lens)), "a paused seek's frame goes to the surface")
        #expect(frames.take(at: 5, rate: 0) != nil)
        clock.advance(60)
        #expect(frames.put(frame(9, lens)), "taking a frame is a refresh too")
    }

    @Test("a newly attached surface gets its own grace")
    func newSurfaceStartsFresh() throws {
        let clock = TestClock()
        let frames = SphericalPreviewFrames(now: clock.read)
        frames.attachDisplay(owner: surface, onActivity: {})
        let lens = try lens()
        #expect(frames.put(frame(0, lens)))
        clock.advance(SphericalPreviewFrames.livenessTimeout * 2)
        #expect(!frames.put(frame(1.0 / 30, lens)))
        let incoming = NSObject()
        frames.attachDisplay(owner: incoming, onActivity: {})
        #expect(frames.put(frame(2.0 / 30, lens)))
    }

    @Test("a frame whose look-ahead this device cannot hold is stitched by the compositor, nothing kept")
    func unbudgetedFramesAreStitched() throws {
        let frames = SphericalPreviewFrames(
            now: { 0 },
            memory: .init(physical: 64 * 32 * 4 * 8, available: nil, share: 1)
        )
        frames.attachDisplay(owner: surface, onActivity: {})
        // 8 frames of memory, 12 needed at 30 fps.
        #expect(!frames.put(frame(0, try lens(), interval: 1.0 / 30)))
        #expect(frames.retainedFrames.count == 0)
        // A smaller frame of another item fits.
        #expect(frames.put(frame(0, try lens(width: 16, height: 8), interval: 1.0 / 30)))
    }

    #if !os(tvOS)
    @Test("the presenter's refresh is what keeps the deferral alive")
    func presenterRefreshKeepsDeferral() throws {
        let clock = TestClock()
        let frames = SphericalPreviewFrames(now: clock.read)
        let presenter = SphericalPreviewPresenter()
        let player = AVPlayer() // the presenter holds it weakly
        presenter.attach(
            player: player, source: SphericalPreviewSource(frames: frames, liveView: LiveSphericalView())
        ) { _, _ in nil }
        defer { presenter.detach() }
        let lens = try lens()
        #expect(frames.put(frame(0, lens)))
        clock.advance(SphericalPreviewFrames.livenessTimeout * 2)
        #expect(!frames.put(frame(1.0 / 30, lens)), "a display link that stopped firing")
        presenter.refresh(at: CACurrentMediaTime())
        #expect(frames.put(frame(2.0 / 30, lens)))
        withExtendedLifetime(player) {}
    }
    #endif
}

private nonisolated final class TestClock: @unchecked Sendable {
    private let lock = NSLock()
    private var seconds = 1_000.0

    var read: @Sendable () -> Double {
        { [self] in
            lock.lock()
            defer { lock.unlock() }
            return seconds
        }
    }

    func advance(_ delta: Double) {
        lock.lock()
        seconds += delta
        lock.unlock()
    }
}
