//
//  SphericalStillContextTests.swift
//  Trimly360KitTests
//
//  How a still is levelled: by the telemetry of its file, read when it is
//  needed, or by the correction the player shows.
//

import TrimlyMediaKitTestSupport
@_spi(Trimly360Kit) import TrimlyMediaKit
import Foundation
import simd
import Testing
@testable import Trimly360Kit

@Suite("Spherical still context")
@MainActor
struct SphericalStillContextTests {
    @Test("a portrait viewport follows its view and square analysis reaches 50 degrees either side")
    func analysisAndViewport() {
        let portrait = SphericalFrameViews.viewport(.back, aspect: .portrait9x16)
        #expect(portrait.source().view(at: 0) == .back)
        for view in SphericalView.fourDirections {
            let square = SphericalFrameViews.square(view)
            #expect(square.frameAspect == 1)
            #expect(abs(atan(view.projection.halfWidth * square.viewportTangentScale) * 180 / .pi - 50) < 1e-9)
        }
    }

    @Test("a timeline looks the same once its clips are known by their place")
    func numberedTimeline() {
        var timeline = SphericalViewTimeline(
            entries: [
                .init(id: "b", start: 3, end: 6, path: .init(.left)), .init(id: "a", start: 0, end: 4, path: .init(.right)),
                .init(id: "still", start: 8, end: 8, path: nil),
            ],
            defaultPath: .init(.up), selectedID: "b"
        )
        timeline.endHoldTolerance = 0.1
        let source = SphericalFrameViews.timeline(timeline).source()
        for time in [0, 2, 3.5, 4.5, 6.05, 7, 8, 9] {
            #expect(source.view(at: time) == timeline.resolve(at: time), "at \(time)")
        }
        #expect(source.view(at: 3.5) == .left, "the selected clip wins")
        #expect(timeline.numbered.numbered == timeline.numbered)
        var other = timeline
        other.endHoldTolerance = nil
        #expect(SphericalFrameViews.timeline(other) != .timeline(timeline))
    }

    private static let tracks = [
        SphericalVideoTrack(id: 1, width: 4096, height: 1344),
        SphericalVideoTrack(id: 6, width: 4096, height: 1344),
    ]

    private static func layout(_ bytes: Data) throws -> SphericalLayout {
        try #require(try SphericalProbeRequest(pathExtension: "360", videoTracks: tracks).inspect(reading: MediaDataSource(bytes)).layout)
    }

    private static func telemetry(_ bytes: Data) throws -> SphericalMotionData {
        try #require(try SphericalMotionReader.read(MediaDataSource(bytes), layout: layout(bytes)))
    }

    @Test("a GoPro still levels by the gravity at its own time once read; other layouts read nothing")
    func stillMotion() async throws {
        let bytes = GoProStub.fileWithGravity(packetCount: 4)
        let data = try Self.telemetry(bytes)
        let counter = TelemetryReadCounter()
        let source = SphericalTelemetrySource { counter.bump(); return data }
        let layout = try Self.layout(bytes)
        let goPro = await SphericalStillContext.levelled(source).motion(for: layout)
        #expect(goPro?.mode == .gravity)
        let parameters = SphericalKernelParameters(layout: layout)
        let front = SphericalOutputProjection.viewport(.front)
        #expect(parameters.rotations(for: front, at: 0) == parameters.rotations(for: front, at: 0, motion: goPro))
        #expect(parameters.rotations(for: front, at: 1.5) != parameters.rotations(for: front, at: 1.5, motion: goPro))
        let unfed = await SphericalStillContext.none.motion(for: layout)
        #expect(unfed == nil, "no source: the start levelling")
        let flat = await SphericalStillContext.levelled(source).motion(for: try Self.layout(GoProStub.file()))
        #expect(flat == nil)
        let osmo = SphericalLayout.dualFisheye(.twoTracks(lens0: 1, lens1: 2), DJICamdBox.nominalOsmo360())
        let fisheye = await SphericalStillContext.levelled(source).motion(for: osmo)
        #expect(fisheye == nil)
        #expect(counter.count == 1, "only the GoPro with gravity asked")
    }

    @Test("a one-shot still can be rendered through the correction on screen, without touching its identity")
    func shownMotionOverridesStillMotion() async throws {
        let bytes = GoProStub.fileWithGravity(packetCount: 4)
        let data = try Self.telemetry(bytes)
        let layout = try Self.layout(bytes)
        let counter = TelemetryReadCounter()
        let source = SphericalTelemetrySource { counter.bump(); return data }

        let samples = (0...40).map {
            SphericalMotionTrack.Sample(time: Double($0) * 0.1, attitude: simd_quatd(angle: 0.01 * Double($0), axis: Vec3(0, 0, 1)))
        }
        let track = try #require(SphericalMotionTrack(samples: samples, worldDown: Vec3(0, 1, 0)))
        let shown = SphericalMotionCorrection(
            mode: .tracked(stabilize: true, horizonLock: true), data: SphericalMotionData(track: track)
        )

        #expect(await SphericalStillContext.showing(shown).motion(for: layout) == shown, "what the player shows, not the layout's default")
        #expect(counter.count == 0)
        // The player showing the layout's start levelling (no correction yet)
        // is also what is on screen: the still does not read the telemetry.
        #expect(await SphericalStillContext.levelled(source).motion(for: layout)?.mode == .gravity)
        #expect(counter.count == 1)
        #expect(await SphericalStillContext.showing(nil).motion(for: layout) == nil)
        #expect(counter.count == 1, "showing a nil correction reads nothing")
    }
}

/// A thread-safe count.
private nonisolated final class TelemetryReadCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var value = 0
    var count: Int { lock.withLock { value } }
    func bump() { lock.withLock { value += 1 } }
}
