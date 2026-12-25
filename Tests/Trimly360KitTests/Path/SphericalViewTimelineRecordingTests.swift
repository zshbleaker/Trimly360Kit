//
//  SphericalViewTimelineRecordingTests.swift
//  Trimly360KitTests
//
//  The timeline's path producers: a playback recording lands in the paths of the
//  targets its frames were shown from — cut where time goes back, simplified,
//  nothing before or after it moved — and a new clip keeps what the picture shows
//  over its range, across every target the range crosses.
//

import CoreMedia
import Foundation
import Testing
@testable import Trimly360Kit

@Suite("Spherical view timeline recording")
struct SphericalViewTimelineRecordingTests {
    typealias Timeline = SphericalViewTimeline<String>
    typealias Sample = SphericalViewPath.Sample

    private let fileView = SphericalView(yawDegrees: 10)
    private let clipView = SphericalView(yawDegrees: -90, pitchDegrees: 20)

    /// "a" [2, 4) with its own view, "b" [6, 8) following the file.
    private func timeline(selected: String? = nil) -> Timeline {
        Timeline(
            entries: [
                .init(id: "a", start: 2, end: 4, path: .init(clipView)),
                .init(id: "b", start: 6, end: 8, path: nil),
            ],
            defaultPath: .init(fileView),
            selectedID: selected
        )
    }

    /// One sample per 1/30 s from `start` to `end`, the yaw going from
    /// `fromYaw` to `toYaw` linearly.
    private func sweep(_ start: Double, _ end: Double, fromYaw: Double, toYaw: Double) -> [Sample] {
        let count = Int(((end - start) * 30).rounded())
        return (0...count).map { index in
            let fraction = Double(index) / Double(count)
            return Sample(
                time: start + fraction * (end - start),
                view: SphericalView(yawDegrees: fromYaw + fraction * (toYaw - fromYaw))
            )
        }
    }

    // MARK: - Segments

    @Test("samples are cut where time goes back; of two at one time the later wins; non-finite times go")
    func segments() {
        let samples = [
            Sample(time: 1, view: .front),
            Sample(time: 1.1, view: .right),
            Sample(time: 1.1, view: .back),
            Sample(time: .nan, view: .left),
            Sample(time: 1.2, view: .left),
            Sample(time: 0.5, view: .up),
            Sample(time: 0.6, view: .down),
        ]
        let segments = Timeline.recordedSegments(samples)
        #expect(segments.count == 2)
        #expect(segments[0].map(\.time) == [1, 1.1, 1.2])
        #expect(segments[0][1].view == .back, "the later sample at one time is the one shown")
        #expect(segments[1].map(\.time) == [0.5, 0.6])
        #expect(Timeline.recordedSegments([]).isEmpty)
    }

    // MARK: - Recording

    @Test("a discrete command takes over the future of the touched target, including the file default")
    func discreteTakesOverTheFuture() throws {
        let moving = try #require(SphericalViewPath(keys: [
            .init(time: 0, view: .front, easesToNext: true),
            .init(time: 5, view: .left, easesToNext: true),
            .init(time: 10, view: .back, easesToNext: false),
        ]))
        var before = timeline()
        before.defaultPath = moving
        let after = before.recording([
            Sample(time: 4.5, view: moving.view(at: 4.5)),
            Sample(time: 5.5, view: .right),
        ], kind: .discrete)
        #expect(after.entries == before.entries)
        for time in [0.0, 1, 2, 4] {
            #expect(SphericalViewPath.distanceDegrees(after.defaultPath.view(at: time), moving.view(at: time)) < 0.02)
        }
        #expect(after.defaultPath.view(at: 10) == .right)
        #expect(after.defaultPath.view(at: 100) == .right)
        #expect(before.recording([], kind: .discrete) == before)
    }

    @Test("a discrete command across a loop removes old keys but keeps new samples from every lap")
    func discreteAcrossLoop() throws {
        let moving = try #require(SphericalViewPath(keys: [
            .init(time: 0, view: .front, easesToNext: false),
            .init(time: 3.5, view: .left, easesToNext: false),
            .init(time: 5, view: .left, easesToNext: false),
        ]))
        let before = Timeline(entries: [.init(id: "a", start: 0, end: 6, path: moving)], defaultPath: .init(fileView))
        let after = before.recording([
            Sample(time: 3, view: .right), Sample(time: 4, view: .back),
            Sample(time: 1, view: .up), Sample(time: 2, view: .down),
        ], kind: .discrete)
        #expect(after.resolve(at: 0.5) == .front)
        #expect(after.resolve(at: 1) == .up)
        #expect(after.resolve(at: 2) == .down)
        #expect(after.resolve(at: 3) == .right)
        #expect(after.resolve(at: 4) == .back)
        #expect(after.resolve(at: 5) == .back)
        #expect(after.defaultPath == before.defaultPath)
    }

    @Test("a continuous recording replaces only its range: the old keys after the rejoin transition stay")
    func continuousPunchesIn() throws {
        let moving = try #require(SphericalViewPath(keys: [
            .init(time: 0, view: .front, easesToNext: true),
            .init(time: 10, view: SphericalView(yawDegrees: 100), easesToNext: true),
            .init(time: 20, view: .back, easesToNext: false),
        ]))
        var before = timeline()
        before.defaultPath = moving
        let after = before.recording(sweep(4.5, 5.5, fromYaw: 45, toYaw: -30))
        #expect(after.entries == before.entries)
        #expect(after.defaultPath.keys.contains { $0.time == 10 } && after.defaultPath.keys.contains { $0.time == 20 })
        #expect(after.defaultPath.view(at: 5.6).yawDegrees == -30, "the released view holds")
        for time in [10.0, 15, 20, 30] {
            #expect(SphericalViewPath.distanceDegrees(after.defaultPath.view(at: time), moving.view(at: time)) < 0.02, "t=\(time)")
        }
        #expect(after.changedPaths(since: before).keys.contains(.fileDefault))
    }

    @Test("a continuous recording in a clip leaves the clip's later keys and the file default alone")
    func continuousInAClip() throws {
        let clipPath = try #require(SphericalViewPath(keys: [
            .init(time: 2, view: .front, easesToNext: true),
            .init(time: 3, view: .right, easesToNext: true),
            .init(time: 4, view: .back, easesToNext: false),
        ]))
        var before = timeline()
        before.entries[0].path = clipPath
        let after = before.recording(sweep(2.1, 2.3, fromYaw: 5, toYaw: 20))
        #expect(after.defaultPath == before.defaultPath)
        let path = try #require(after.entries.first { $0.id == "a" }?.path)
        #expect(path.keys.contains { $0.time == 3 } && path.keys.contains { $0.time == 4 })
        #expect(Set(after.changedPaths(since: before).keys) == [.clip("a")])
    }

    @Test("a recording simplified to one view keeps its actual punch-in and punch-out times")
    func nearlyStillRecordingKeepsItsRange() throws {
        let path = try #require(SphericalViewPath(keys: [
            .init(time: 0, view: .back, easesToNext: false),
            .init(time: 5, view: .right, easesToNext: false),
            .init(time: 15, view: .left, easesToNext: false),
        ]))
        let before = Timeline(entries: [.init(id: "a", start: 0, end: 20, path: path)], defaultPath: .init(fileView))
        let after = before.recording([
            Sample(time: 10, view: .right),
            Sample(time: 11, view: SphericalView(yawDegrees: 90.1)),
            Sample(time: 12, view: .right),
        ])
        for time in [0.0, 4, 5, 9, 15, 19] {
            #expect(after.resolve(at: time) == before.resolve(at: time), "t=\(time)")
        }
        for time in [10.0, 11, 12, 12.5] {
            #expect(after.resolve(at: time) == .right, "t=\(time)")
        }
        let written = try #require(after.entries[0].path)
        #expect(written.keys.map(\.time) == [0, 5, 10, 12, 12.5, 13.5, 15])
        #expect(after.resolve(at: 13.5) == before.resolve(at: 13.5))
    }

    @Test("continuous: a loop keeps every lap's samples and the old key after both")
    func continuousAcrossLoop() throws {
        let moving = try #require(SphericalViewPath(keys: [
            .init(time: 0, view: .front, easesToNext: false),
            .init(time: 5.5, view: .left, easesToNext: false),
        ]))
        let before = Timeline(entries: [.init(id: "a", start: 0, end: 6, path: moving)], defaultPath: .init(fileView))
        let after = before.recording([
            Sample(time: 3, view: .right), Sample(time: 4, view: .back),
            Sample(time: 1, view: .up), Sample(time: 2, view: .down),
        ])
        #expect(after.resolve(at: 1) == .up)
        #expect(after.resolve(at: 3) == .right)
        #expect(after.resolve(at: 4) == .back)
        #expect(after.resolve(at: 5.5) == .left, "the key after the loop's laps is kept")
    }

    @Test("a continuous recording keeps the key cap and still keeps the later keys")
    func continuousKeepsTheCap() throws {
        let later = try #require(SphericalViewPath(keys: [
            .init(time: 0, view: .front, easesToNext: true),
            .init(time: 40, view: .left, easesToNext: true),
            .init(time: 50, view: .back, easesToNext: false),
        ]))
        var before = timeline()
        before.defaultPath = later
        // With the types written out: Swift 6.3 gives up on inferring them.
        let zigzag: [Sample] = (0...3_000).map { (index: Int) -> Sample in
            let yaw: Double = index % 2 == 0 ? 60 : -60 + Double(index % 7)
            return Sample(time: 4 + Double(index) / 100, view: SphericalView(yawDegrees: yaw))
        }
        let after = before.recording(zigzag)
        let recordedKeys = after.defaultPath.keys.filter { $0.time >= 4 && $0.time <= 34 }
        #expect(recordedKeys.count <= Timeline.recordingMaximumKeys)
        #expect(after.defaultPath.keys.contains { $0.time == 40 } && after.defaultPath.keys.contains { $0.time == 50 })
    }

    @Test("keyframes replaced after a recording: none for a continuous one, the old future for a discrete one")
    func futureKeysReplaced() throws {
        let moving = try #require(SphericalViewPath(keys: [
            .init(time: 0, view: .front, easesToNext: true),
            .init(time: 10, view: SphericalView(yawDegrees: 100), easesToNext: true),
            .init(time: 20, view: .back, easesToNext: false),
        ]))
        var before = timeline()
        before.defaultPath = moving
        let samples = sweep(4.5, 5.5, fromYaw: 45, toYaw: -30)
        #expect(before.recording(samples).futureKeysReplaced(since: before) == 0)
        #expect(before.recording([Sample(time: 4.5, view: .right)], kind: .discrete).futureKeysReplaced(since: before) == 2)
        #expect(before.futureKeysReplaced(since: before) == 0)
    }

    @Test("a recording outside clips lands on the file's path only; the time around it is unchanged")
    func recordingOnTheFile() {
        let before = timeline()
        let after = before.recording(sweep(4.5, 5.5, fromYaw: 10, toYaw: 70))
        #expect(after.entries == before.entries, "no clip was shown from")
        #expect(after.resolve(at: 1) == fileView)
        #expect(abs(after.resolve(at: 5).yawDegrees - 40) < 0.3)
        #expect(after.resolve(at: 5.5).yawDegrees == 70)
        #expect(after.resolve(at: 6.5).yawDegrees == 70, "the last view holds, also in a clip following the file")
        #expect(after.changedPaths(since: before) == [.fileDefault: after.defaultPath])
    }

    @Test("a recording crossing a clip is cut by target: each part lands where it was shown from")
    func recordingAcrossTargets() throws {
        let before = timeline()
        let samples = sweep(1, 3, fromYaw: 0, toYaw: 60)
        let after = before.recording(samples)
        let clip = try #require(after.entries.first { $0.id == "a" }?.path)
        #expect(!clip.isConstant)
        #expect(!after.defaultPath.isConstant)
        // Every sample is shown again by the timeline, within the tolerance.
        for sample in samples where sample.time < 3 {
            let error = SphericalViewPath.distanceDegrees(after.resolve(at: sample.time), sample.view)
            #expect(error <= Timeline.recordingToleranceDegrees + 0.01, "t=\(sample.time)")
        }
        // Each part holds its last view up to its target's next key — none
        // here, so for ever; before the recording each path is as it was.
        #expect(abs(after.defaultPath.view(at: 1.99).yawDegrees - 29) < 0.01)
        #expect(after.defaultPath.view(at: 0.5) == fileView)
        #expect(clip.view(at: 1.5) == clipView)
        #expect(clip.view(at: 3.5).yawDegrees == 60)
        #expect(after.entries.first { $0.id == "b" }?.path == nil, "a clip nothing was shown from stays following")
        #expect(Set(after.changedPaths(since: before).keys) == [.fileDefault, .clip("a")])
    }

    @Test("a clip following the file gets a path of its own: the file's as it was, with the recording on it")
    func recordingIntoAFollowingClip() throws {
        let before = timeline()
        let after = before.recording(sweep(6.5, 7.5, fromYaw: 10, toYaw: 100))
        let clip = try #require(after.entries.first { $0.id == "b" }?.path)
        #expect(clip.view(at: 6.2) == fileView)
        #expect(clip.view(at: 7.5).yawDegrees == 100)
        #expect(after.defaultPath == before.defaultPath, "the file is not where the frames were shown from")
        #expect(after.changedPaths(since: before) == [.clip("b"): clip])
    }

    @Test("where clips overlap, the recording follows the picture's rule: the selected clip")
    func recordingFollowsTheSelection() {
        var overlapping = timeline(selected: "a")
        overlapping.entries.append(.init(id: "c", start: 3, end: 5, path: .init(.back)))
        let after = overlapping.recording(sweep(3.2, 3.8, fromYaw: 0, toYaw: 30))
        #expect(Set(after.changedPaths(since: overlapping).keys) == [.clip("a")])
    }

    @Test("a recording that stood still is a hold over its time, not a motion")
    func stillRecording() {
        let before = timeline()
        let still = (0...30).map { Sample(time: 4.5 + Double($0) / 30, view: .right) }
        let after = before.recording(still)
        #expect(after.resolve(at: 4.2) == fileView)
        #expect(after.resolve(at: 4.5) == .right)
        #expect(after.resolve(at: 5.4) == .right)
        #expect(after.defaultPath.keys.count == 3)
    }

    @Test("a long recording is simplified within the tolerance")
    func simplification() {
        let samples = sweep(4.1, 5.9, fromYaw: 0, toYaw: 90)
        let after = timeline().recording(samples)
        #expect(after.defaultPath.keys.count < samples.count / 4)
        for sample in samples {
            let error = SphericalViewPath.distanceDegrees(after.resolve(at: sample.time), sample.view)
            #expect(error <= Timeline.recordingToleranceDegrees + 0.01)
        }
    }

    @Test("recording preserves a quarter-turn of the image at and near both poles", arguments: [-90.0, -89.99, 89.99, 90.0])
    func recordingPreservesPolarRotation(pitch: Double) throws {
        let start = SphericalView(yawDegrees: 0, pitchDegrees: pitch, fovDegrees: 300)
        let turned = SphericalView(yawDegrees: 90, pitchDegrees: pitch, fovDegrees: 300)
        let before = Timeline(entries: [], defaultPath: .init(start))
        let after = before.recording([
            .init(time: 10, view: start),
            .init(time: 11, view: turned),
            .init(time: 12, view: start),
        ])
        let path = try JSONDecoder().decode(SphericalViewPath.self, from: JSONEncoder().encode(after.defaultPath))
        #expect(path.view(at: 10) == start)
        #expect(path.view(at: 11) == turned)
        #expect(path.view(at: 12) == start)
    }

    @Test("two segments (a seek between them) are two motions: no easing across the gap")
    func twoSegments() {
        let samples = sweep(4.5, 5, fromYaw: 0, toYaw: 30) + sweep(0.5, 1, fromYaw: 90, toYaw: 120)
        let after = timeline().recording(samples)
        #expect(after.resolve(at: 0.5).yawDegrees == 90)
        #expect(after.resolve(at: 1.5).yawDegrees == 120, "holds until the next motion")
        #expect(after.resolve(at: 4.5).yawDegrees == 0, "the later motion starts where it started, not eased into")
    }

    @Test("no samples change nothing")
    func emptyRecording() {
        #expect(timeline().recording([]) == timeline())
        #expect(timeline().changedPaths(since: timeline()).isEmpty)
    }

    // MARK: - A new clip's path

    @Test("a range inside one target keeps that target's path over it")
    func pathOverOneTarget() throws {
        let moving = try #require(SphericalViewPath(keys: [
            .init(time: 0, view: .front, easesToNext: true),
            .init(time: 10, view: SphericalView(yawDegrees: 100), easesToNext: false),
        ]))
        var t = timeline()
        t.defaultPath = moving
        let path = t.path(over: 4.2...5.8)
        #expect(path == moving.slice(4.2...5.8))
        #expect(t.path(over: 2.5...3.5) == .init(clipView))
        #expect(t.path(over: 5...5) == .init(moving.view(at: 5)), "an instant is the constant path of its view")
    }

    @Test("a range across targets shows what the picture shows at each time")
    func pathAcrossTargets() throws {
        let moving = try #require(SphericalViewPath(keys: [
            .init(time: 0, view: .front, easesToNext: true),
            .init(time: 10, view: SphericalView(yawDegrees: 100), easesToNext: false),
        ]))
        var t = timeline()
        t.defaultPath = moving
        let path = t.path(over: 1...5)
        for time in stride(from: 1.0, through: 5.0, by: 0.25) where abs(time - 2) > 0.01 && abs(time - 4) > 0.01 {
            #expect(SphericalViewPath.distanceDegrees(path.view(at: time), t.resolve(at: time)) < 0.02, "t=\(time)")
        }
        #expect(path.view(at: 2) == clipView, "the switch lands on the clip's start")
        #expect(SphericalViewPath.distanceDegrees(path.view(at: 4), t.resolve(at: 4)) < 0.02)
        #expect(abs(path.view(at: 1.998).yawDegrees - moving.view(at: 1.998).yawDegrees) < 0.02)
    }

    @Test("a new clip retains both sides of hard cuts at fractional frame rates", arguments: [30_000, 24_000] as [CMTimeScale])
    func pathKeepsSourceFrameCuts(timescale: CMTimeScale) throws {
        func seconds(_ frame: Int) -> Double {
            CMTime(value: Int64(frame) * 1001, timescale: timescale).seconds
        }
        let moving = try #require(SphericalViewPath(keys: [
            .init(time: 0, view: .front, easesToNext: true),
            .init(time: seconds(24), view: .left, easesToNext: false),
        ]))
        // Both cuts would round up to the next millisecond.
        let start = seconds(timescale == 30_000 ? 2 : 1), end = seconds(18)
        let timeline = Timeline(
            entries: [.init(id: "right", start: start, end: end, path: .init(.right))],
            defaultPath: moving
        )
        let path = timeline.path(over: 0...seconds(23))
        let decoded = try JSONDecoder().decode(SphericalViewPath.self, from: JSONEncoder().encode(path))
        #expect(decoded == path)
        #expect(decoded.keys.contains { $0.time == start })
        #expect(decoded.keys.contains { $0.time == end })
        #expect(decoded.view(at: start.nextDown) != .right)
        #expect(decoded.view(at: end.nextDown) == .right)
        for frame in 0...23 {
            let time = seconds(frame)
            #expect(SphericalViewPath.distanceDegrees(decoded.view(at: time), timeline.resolve(at: time)) < 0.02, "frame \(frame)")
        }
        let endingAtCut = timeline.path(over: 0...start)
        #expect(endingAtCut.view(at: start) == .right)
        #expect(endingAtCut.view(at: start.nextDown) != .right)
    }

    // MARK: - A look that is not an edit

    @Test("a recording that does not write clips leaves every clip's path and folds only into the file's")
    func recordingWithoutClips() {
        let before = timeline()
        // From outside the clips, through "a" [2, 4), out again.
        let samples = sweep(1, 5, fromYaw: 0, toYaw: 120)
        let after = before.recording(samples, writingClips: false)
        #expect(after.entries == before.entries, "no clip took the samples shown over it")
        #expect(after.defaultPath != before.defaultPath)
        #expect(Set(after.changedPaths(since: before).keys) == [.fileDefault])
        #expect(abs(after.defaultPath.view(at: 1.5).yawDegrees - 15) < 0.5)
        #expect(abs(after.defaultPath.view(at: 4.5).yawDegrees - 105) < 0.5)

        // By default a recording writes where its frames were shown, as before.
        #expect(before.recording(samples).changedPaths(since: before)[.clip("a")] != nil)
    }

    @Test("a recording that does not write clips and stays inside one changes nothing")
    func recordingOnlyInsideAClip() {
        let before = timeline()
        #expect(before.recording(sweep(2.2, 3.5, fromYaw: 0, toYaw: 60), writingClips: false) == before)
    }
}
