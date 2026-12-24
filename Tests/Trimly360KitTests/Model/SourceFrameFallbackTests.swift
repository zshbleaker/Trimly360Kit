//
//  SourceFrameFallbackTests.swift
//  Trimly360KitTests
//
//  The compositor's stand-in for a missing lens frame (the GoPro tracks end a
//  frame apart, seeks deliver nil frames): the track's last frame, only when
//  recent and not from after a backward seek.
//

import Foundation
import Testing
@testable import Trimly360Kit

@Suite("Spherical source frame fallback")
struct SourceFrameFallbackTests {
    @Test("delivered frames pass through and are kept")
    func delivered() {
        var fallback = SourceFrameFallback<String>()
        let result = fallback.resolve(time: 1, delivered: [(1, "a1"), (6, "b1")])
        #expect(result.frames == ["a1", "b1"])
        #expect(result.reused == 0)
    }

    @Test("a missing frame takes the track's last one within the age limit — the GoPro tail")
    func recentFrameStandsIn() {
        var fallback = SourceFrameFallback<String>(maximumAge: 0.1)
        _ = fallback.resolve(time: 74.6413, delivered: [(1, "a"), (6, "b")])
        let tail = fallback.resolve(time: 74.6746, delivered: [(1, "a2"), (6, nil)])
        #expect(tail.frames == ["a2", "b"])
        #expect(tail.reused == 1)
    }

    @Test("a frame older than the limit does not stand in: no frozen lens")
    func oldFrameDoesNot() {
        var fallback = SourceFrameFallback<String>(maximumAge: 0.1)
        _ = fallback.resolve(time: 1, delivered: [(1, "a"), (6, "b")])
        let late = fallback.resolve(time: 1.2, delivered: [(1, "a2"), (6, nil)])
        #expect(late.frames == ["a2", nil])
        #expect(late.reused == 0)
    }

    @Test("export checks each track's gap within the selected range")
    func exportGap() {
        var fallback = SourceFrameFallback<String>()
        _ = fallback.resolve(time: 1, delivered: [(1, "a"), (2, "b")])
        let start = fallback.resolve(time: 2, delivered: [(1, "a2"), (2, nil), (3, nil)], requiredFrom: 2)
        #expect(start.missingTrack == nil, "frames before the clip do not count toward a gap")
        let brief = fallback.resolve(time: 2.05, delivered: [(1, "a3"), (2, "b3"), (3, nil)], requiredFrom: 2)
        #expect(brief.missingTrack == nil)
        let late = fallback.resolve(time: 2.11, delivered: [(1, "a4"), (2, nil), (3, nil)], requiredFrom: 2)
        #expect(late.frames == ["a4", "b3", nil])
        #expect(late.missingTrack == 3, "a track that never delivered a frame can also fail an export")
        let resumed = fallback.resolve(time: 2.12, delivered: [(1, "a5"), (2, "b5"), (3, "c5")], requiredFrom: 2)
        #expect(resumed.missingTrack == nil)
    }

    @Test("a backward seek drops what was kept: those frames belong after it")
    func backwardSeekClears() {
        var fallback = SourceFrameFallback<String>(maximumAge: 0.1)
        _ = fallback.resolve(time: 5, delivered: [(1, "a5"), (6, "b5")])
        let back = fallback.resolve(time: 4.98, delivered: [(1, nil), (6, "b4")])
        #expect(back.frames == [nil, "b4"])
        #expect(back.reused == 0)
    }

    @Test("reset forgets every track")
    func reset() {
        var fallback = SourceFrameFallback<String>()
        _ = fallback.resolve(time: 1, delivered: [(1, "a")])
        fallback.reset()
        #expect(fallback.resolve(time: 1.01, delivered: [(1, nil)]).frames == [nil])
    }
}
