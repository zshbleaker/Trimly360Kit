//
//  LiveSphericalViewTests.swift
//  Trimly360KitTests
//
//  The view a composition reads per frame: it holds the committed clip timeline
//  plus the drag in flight, and a composition time reads the view a commit would
//  produce — the draft lands where it would be committed (one clip, or the file
//  default and every clip following it), and nowhere else.
//

import Foundation
import Testing
@testable import Trimly360Kit

@Suite("Live spherical view")
struct LiveSphericalViewTests {
    typealias Timeline = SphericalViewTimeline<UUID>

    private let first = UUID()
    private let second = UUID()
    private let fileDefault = SphericalView(yawDegrees: 10)
    private let own = SphericalView(yawDegrees: 120, pitchDegrees: 15, fovDegrees: 70)

    /// [0, 2): a clip with its own view; [4, 6): a clip following the default.
    private func timeline() -> Timeline {
        Timeline(
            entries: [
                .init(id: first, start: 0, end: 2, path: .init(own)),
                .init(id: second, start: 4, end: 6, path: nil),
            ],
            defaultPath: .init(fileDefault)
        )
    }

    @Test("a single view is the default everywhere")
    func singleView() {
        let box = LiveSphericalView<UUID>(SphericalView(yawDegrees: 30))
        #expect(box.view(at: 0) == SphericalView(yawDegrees: 30))
        #expect(box.view(at: 99) == SphericalView(yawDegrees: 30))
        #expect(box.editTarget(at: 5) == .fileDefault)
    }

    @Test("a committed timeline is resolved per composition time")
    func resolvesTheTimeline() {
        let box = LiveSphericalView<UUID>()
        box.timeline = timeline()
        #expect(box.view(at: 1) == own)
        #expect(box.view(at: 3) == fileDefault)
        #expect(box.view(at: 5) == fileDefault)
        #expect(box.editTarget(at: 1) == .clip(first))
        #expect(box.editTarget(at: 5) == .clip(second))
        #expect(box.editTarget(at: 3) == .fileDefault)
    }

    @Test("a clip's draft shows in that clip only")
    func clipDraft() {
        let box = LiveSphericalView<UUID>()
        box.timeline = timeline()
        let dragged = SphericalView(yawDegrees: -60)
        box.draft = .point(dragged, on: .clip(first), at: 1)
        #expect(box.view(at: 1) == dragged)
        #expect(box.view(at: 3) == fileDefault)
        #expect(box.view(at: 5) == fileDefault)
        // The committed timeline is untouched until the commit.
        #expect(box.timeline == timeline())
    }

    @Test("a default draft shows outside clips and in clips that follow the default")
    func defaultDraft() {
        let box = LiveSphericalView<UUID>()
        box.timeline = timeline()
        let dragged = SphericalView(yawDegrees: 90)
        box.draft = .point(dragged, on: .fileDefault, at: 1)
        #expect(box.view(at: 1) == own)
        #expect(box.view(at: 3) == dragged)
        #expect(box.view(at: 5) == dragged)
    }

    @Test("committing folds the draft into the timeline; cancelling drops it")
    func commitAndCancel() {
        let box = LiveSphericalView<UUID>()
        box.timeline = timeline()
        let dragged = SphericalView(yawDegrees: -60)
        box.draft = .point(dragged, on: .clip(first), at: 1)
        box.commitDraft()
        #expect(box.draft == nil)
        #expect(box.view(at: 1) == dragged)
        #expect(box.timeline.entries.first?.path == SphericalViewPath(dragged))

        box.draft = .point(SphericalView(yawDegrees: 1), on: .clip(first), at: 1)
        box.draft = nil
        #expect(box.view(at: 1) == dragged)
    }

    @Test("a replaced timeline keeps a draft whose clip is still there, drops one whose clip is gone")
    func timelineReplacementAndDraft() {
        let box = LiveSphericalView<UUID>()
        box.timeline = timeline()
        let dragged = SphericalView(yawDegrees: -60)
        box.draft = .point(dragged, on: .clip(first), at: 1)
        var moved = timeline()
        moved.entries[0].end = 3
        box.timeline = moved
        #expect(box.view(at: 2.5) == dragged)

        box.timeline = Timeline(entries: [], defaultPath: .init(fileDefault))
        #expect(box.draft == nil)
        #expect(box.view(at: 1) == fileDefault)
    }

    @Test("written values are normalized, so the kernel never sees a wild angle or FOV")
    func normalizes() {
        let box = LiveSphericalView<UUID>()
        box.draft = .point(SphericalView(yawDegrees: 540, pitchDegrees: 200, fovDegrees: 500), on: .fileDefault, at: 1)
        let view = box.view(at: 0)
        #expect(view.yawDegrees == 180)
        #expect(view.pitchDegrees == 90)
        #expect(view.fovDegrees == SphericalView.fovRange.upperBound)
    }

    // MARK: - Paths

    @Test("a box over a constant path is the box over its view, at every time")
    func constantPathBox() {
        let view = SphericalView(yawDegrees: 30, pitchDegrees: -12, fovDegrees: 70)
        let byPath = LiveSphericalView<UUID>(SphericalViewPath(view))
        let byView = LiveSphericalView<UUID>(view)
        for time in [0.0, 1.5, 99] {
            #expect(byPath.view(at: time) == byView.view(at: time))
        }
        #expect(byPath.timeline == byView.timeline)
    }

    @Test("a moving path is read at each composition time; a paused draft on it is a point edit")
    func movingPathBox() throws {
        let path = try #require(SphericalViewPath(keys: [
            .init(time: 0, view: SphericalView(yawDegrees: -40), easesToNext: true),
            .init(time: 2, view: SphericalView(yawDegrees: 40), easesToNext: false),
        ]))
        let box = LiveSphericalView<UUID>(path)
        #expect(box.view(at: 0) == SphericalView(yawDegrees: -40))
        #expect(box.view(at: 1) == path.view(at: 1))
        #expect(box.view(at: 5) == SphericalView(yawDegrees: 40))

        var clipTimeline = timeline()
        clipTimeline.entries[0].path = path
        box.timeline = clipTimeline
        #expect(box.view(at: 1) == path.view(at: 1))
        let dragged = SphericalView(yawDegrees: 100)
        box.draft = .point(dragged, on: .clip(first), at: 1)
        #expect(box.view(at: 1) == path.setting(dragged, at: 1).view(at: 1))
        #expect(box.view(at: 0.5) == path.setting(dragged, at: 1).view(at: 0.5),
                "inside an easing stretch the motion passes through the dragged view")
        #expect(box.view(at: 0.5) != dragged)
        box.draft = nil
        #expect(box.view(at: 1) == path.view(at: 1))
    }

    // MARK: - Recording

    @Test("a recording draft shows the finger's view at every time, whatever the target there")
    func recordingShowsEverywhere() {
        let box = LiveSphericalView<UUID>()
        box.timeline = timeline()
        box.draft = .recording(.right)
        #expect(box.isRecording)
        #expect(box.view(at: 1) == .right && box.view(at: 3) == .right && box.view(at: 5) == .right)
        #expect(box.editTarget(at: 1) == .clip(first), "targets still read the committed rule")
    }

    @Test("what was shown under a recording is folded into the targets it was shown from")
    func recordingFolds() throws {
        let box = LiveSphericalView<UUID>()
        box.timeline = timeline()
        box.draft = .recording(SphericalView(yawDegrees: 0))
        for index in 0...30 {
            let time = 0.5 + Double(index) / 30
            let view = SphericalView(yawDegrees: Double(index))
            box.draft = .recording(view)
            box.recordShown(view, at: time)
        }
        let recording = try #require(box.finishRecording(committing: true))
        #expect(!box.isRecording)
        #expect(recording.before == timeline())
        #expect(recording.after == timeline().recording((0...30).map {
            .init(time: 0.5 + Double($0) / 30, view: SphericalView(yawDegrees: Double($0)))
        }))
        #expect(box.timeline == recording.after, "the picture keeps the recording until the caller's commit arrives")
        #expect(abs(box.view(at: 1).yawDegrees - 15) < 0.3)
        #expect(box.view(at: 0.2) == own, "before the recording the clip shows what it did")
        #expect(box.view(at: 3) == fileDefault, "another target is untouched")
        #expect(box.view(at: 5) == fileDefault)
        #expect(box.finishRecording(committing: true) == nil)
    }

    @Test("a dropped recording puts the box back; other drafts record nothing")
    func recordingDropped() throws {
        let box = LiveSphericalView<UUID>()
        box.timeline = timeline()
        box.draft = .recording(.back)
        box.recordShown(.back, at: 3)
        let recording = try #require(box.finishRecording(committing: false))
        #expect(recording.after != recording.before)
        #expect(box.timeline == timeline())
        #expect(box.view(at: 3) == fileDefault)

        box.draft = .point(.left, on: .fileDefault, at: 3)
        box.recordShown(.left, at: 3)
        #expect(box.finishRecording(committing: true) == nil, "a point draft is no recording")
        box.draft = .recording(.up)
        box.recordShown(.up, at: 3)
        box.draft = .point(.left, on: .fileDefault, at: 3)
        box.draft = .recording(.up)
        #expect(box.finishRecording(committing: true)?.after == timeline(), "switching kinds dropped the samples")
    }

    @Test("a replaced timeline keeps a recording and its samples")
    func recordingSurvivesTimelineReplacement() throws {
        let box = LiveSphericalView<UUID>()
        box.timeline = timeline()
        box.draft = .recording(.back)
        box.recordShown(.back, at: 4.5)
        box.timeline = Timeline(entries: [], defaultPath: .init(fileDefault))
        #expect(box.isRecording)
        let recording = try #require(box.finishRecording(committing: true))
        #expect(recording.after.defaultPath.view(at: 4.5) == .back)
    }

    // MARK: - Finishing outside the lock

    /// A recording of `count` samples from source time 3 on, in the default's stretch.
    private func recorded(_ box: LiveSphericalView<UUID>, count: Int = 30) -> [SphericalViewPath.Sample] {
        box.timeline = timeline()
        box.draft = .recording(.back)
        let samples = (0..<count).map {
            SphericalViewPath.Sample(time: 3 + Double($0) / 60, view: SphericalView(yawDegrees: Double($0)))
        }
        for sample in samples { box.recordShown(sample.view, at: sample.time) }
        return samples
    }

    /// Whether `work`, run on another thread, finishes within ten seconds (a hang detector, not a speed check) —
    /// false while this thread holds the box's lock. A thread of its own: the tests beside this one may keep every
    /// thread of the shared pools busy for longer.
    private static func completes(_ work: @escaping @Sendable () -> Void) -> Bool {
        let done = DispatchSemaphore(value: 0)
        Thread.detachNewThread {
            work()
            done.signal()
        }
        return done.wait(timeout: .now() + 10) == .success
    }

    @Test("a recording is simplified outside the box's lock; frames keep reading the finger's view meanwhile")
    func finishSimplifiesOutsideTheLock() throws {
        let box = LiveSphericalView<UUID>()
        let samples = recorded(box)
        var readable = false
        var calls = 0
        let shownMeanwhile = ViewSink()
        let recording = try #require(box.finishRecording(committing: true) { before, recorded in
            calls += 1
            readable = Self.completes {
                shownMeanwhile.set(box.view(at: 1))
                // A frame drawn after the finger lifted is not part of the recording.
                box.recordShown(.up, at: 3.9)
            }
            return before.recording(recorded, kind: .continuous)
        })
        #expect(readable, "the compositor and the surface read the view under this lock every frame")
        #expect(shownMeanwhile.value == .back, "until the commit, the picture is still the recording's")
        #expect(calls == 1)
        #expect(recording.after == timeline().recording(samples))
        #expect(box.timeline == recording.after)
        #expect(!box.isRecording)
    }

    @Test("a timeline committed while a recording is simplified is kept, the recording applied over it")
    func timelineReplacedDuringFinish() throws {
        let box = LiveSphericalView<UUID>()
        let samples = recorded(box)
        let replaced = Timeline(entries: [.init(id: first, start: 0, end: 2, path: .init(own))], defaultPath: .init(.left))
        var calls = 0
        let recording = try #require(box.finishRecording(committing: true) { before, recorded in
            calls += 1
            if calls == 1 { #expect(Self.completes { box.timeline = replaced }) }
            return before.recording(recorded, kind: .continuous)
        })
        #expect(calls == 2, "simplified again over the timeline that arrived")
        #expect(recording.before == replaced)
        #expect(recording.after == replaced.recording(samples))
        #expect(box.timeline == recording.after, "neither the commit nor the recording is lost")
    }

    @Test("a draft that ended the recording while it was simplified wins: nothing is committed")
    func draftReplacedDuringFinish() {
        let box = LiveSphericalView<UUID>()
        _ = recorded(box)
        let finished = box.finishRecording(committing: true) { before, recorded in
            #expect(Self.completes { box.draft = .point(.left, on: .fileDefault, at: 3) })
            return before.recording(recorded, kind: .continuous)
        }
        #expect(finished == nil)
        #expect(box.timeline == timeline())
        #expect(box.draft == .point(.left, on: .fileDefault, at: 3))

        // A new recording started meanwhile is not the one being finished either.
        _ = recorded(box)
        let restarted = box.finishRecording(committing: true) { before, recorded in
            #expect(Self.completes {
                box.draft = nil
                box.draft = .recording(.down)
            })
            return before.recording(recorded, kind: .continuous)
        }
        #expect(restarted == nil)
        #expect(box.isRecording)
    }

    // MARK: - Compacting while recording

    @Test("a long recording is compacted as it goes, and still lands within the tolerance on every target")
    func longRecordingIsCompacted() throws {
        let box = LiveSphericalView<UUID>()
        box.timeline = timeline()
        box.draft = .recording(.back)
        // 20 s at 120 Hz from source time 3, through the clip [4, 6) that
        // follows the default: three runs on two targets.
        let samples = (0..<2_400).map { index -> SphericalViewPath.Sample in
            let time = 3 + Double(index) / 120
            return .init(time: time, view: SphericalView(yawDegrees: 40 * sin(time), pitchDegrees: 10 * sin(0.7 * time)))
        }
        for sample in samples { box.recordShown(sample.view, at: sample.time) }
        #expect(box.recordedSampleCount < samples.count / 4, "held \(box.recordedSampleCount) of \(samples.count)")

        let recording = try #require(box.finishRecording(committing: true))
        #expect(Set(recording.after.changedPaths(since: timeline()).keys) == [.fileDefault, .clip(second)])
        let bound = Timeline.recordingToleranceDegrees + LiveSphericalView<UUID>.compactionToleranceDegrees + 0.01
        for sample in samples {
            let error = SphericalViewPath.distanceDegrees(recording.after.resolve(at: sample.time), sample.view)
            #expect(error <= bound, "t=\(sample.time) off by \(error)°")
        }
        #expect(box.recordedSampleCount == 0)
    }

    @Test("a recording shorter than a batch is folded exactly as recorded")
    func shortRecordingIsUntouched() throws {
        let box = LiveSphericalView<UUID>()
        let samples = recorded(box, count: LiveSphericalView<UUID>.compactionBatch - 1)
        #expect(box.recordedSampleCount == samples.count)
        let recording = try #require(box.finishRecording(committing: true))
        #expect(recording.after == timeline().recording(samples))
    }

    @Test("reads and writes from many threads at once stay consistent")
    func concurrentAccess() async {
        let box = LiveSphericalView<UUID>()
        box.timeline = timeline()
        await withTaskGroup(of: Void.self) { group in
            for index in 0..<64 {
                group.addTask {
                    if index.isMultiple(of: 2) {
                        box.draft = .point(SphericalView(yawDegrees: Double(index)), on: .fileDefault, at: 1)
                    } else {
                        _ = box.view(at: Double(index % 7))
                    }
                }
            }
        }
        #expect(box.view(at: 1) == own)
    }
}

private nonisolated final class ViewSink: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: SphericalView?
    var value: SphericalView? {
        lock.lock()
        defer { lock.unlock() }
        return stored
    }
    func set(_ view: SphericalView) {
        lock.lock()
        stored = view
        lock.unlock()
    }
}
