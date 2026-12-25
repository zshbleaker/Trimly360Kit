//
//  SphericalViewTimelineTests.swift
//  Trimly360KitTests
//
//  Time → view: the selected clip that contains the time, else the containing
//  clip with the smallest start (the one already covering the playhead), else
//  the file default; a clip without a view of its own follows the default, and
//  `editTarget` and `resolve` use the same rule. Each target holds a view path,
//  read at the time.
//

import Foundation
import Testing
@testable import Trimly360Kit

@Suite("Spherical view timeline")
struct SphericalViewTimelineTests {
    typealias Timeline = SphericalViewTimeline<String>
    typealias Entry = Timeline.Entry

    private let fileDefault = SphericalView(yawDegrees: 10)
    private let a = SphericalView(yawDegrees: 45)
    private let b = SphericalView(yawDegrees: -90, pitchDegrees: 20)
    private let c = SphericalView(yawDegrees: 180, fovDegrees: 60)

    private func timeline(_ entries: [Entry], selected: String? = nil) -> Timeline {
        Timeline(entries: entries, defaultPath: .init(fileDefault), selectedID: selected)
    }

    @Test("outside every clip the file default is the view and the edit target")
    func outside() {
        let t = timeline([Entry(id: "a", start: 2, end: 4, path: .init(a))])
        #expect(t.resolve(at: 0) == fileDefault)
        #expect(t.resolve(at: 5) == fileDefault)
        #expect(t.editTarget(at: 1) == .fileDefault)
        #expect(timeline([]).resolve(at: 3) == fileDefault)
        #expect(timeline([]).editTarget(at: 3) == .fileDefault)
    }

    @Test("inside a clip its view wins; a clip's range is [start, end)")
    func inside() {
        let t = timeline([Entry(id: "a", start: 2, end: 4, path: .init(a))])
        #expect(t.resolve(at: 2) == a)
        #expect(t.resolve(at: 3.999) == a)
        #expect(t.resolve(at: 4) == fileDefault)
        #expect(t.editTarget(at: 3) == .clip("a"))
        #expect(t.editTarget(at: 4) == .fileDefault)
    }

    @Test("a screenshot clip of zero length owns exactly its instant")
    func screenshot() {
        let t = timeline([Entry(id: "s", start: 3, end: 3, path: .init(c))])
        #expect(t.resolve(at: 3) == c)
        #expect(t.resolve(at: 3.0001) == fileDefault)
        #expect(t.editTarget(at: 3) == .clip("s"))
    }

    @Test("where clips overlap, the selected one wins, else the one with the smallest start")
    func overlap() {
        let entries = [Entry(id: "a", start: 0, end: 10, path: .init(a)), Entry(id: "b", start: 4, end: 8, path: .init(b)), Entry(id: "c", start: 6, end: 12, path: .init(c))]
        let unselected = timeline(entries)
        #expect(unselected.resolve(at: 2) == a)
        #expect(unselected.resolve(at: 5) == a, "a already covers the time; keep it over b")
        #expect(unselected.resolve(at: 7) == a, "a still covers; do not jump to the later-started clip")
        #expect(unselected.resolve(at: 9) == a)
        #expect(unselected.resolve(at: 11) == c, "after a ends, switch to the remaining clip")
        #expect(unselected.editTarget(at: 7) == .clip("a"))
        #expect(unselected.editTarget(at: 11) == .clip("c"))

        let selectedB = timeline(entries, selected: "b")
        #expect(selectedB.resolve(at: 5) == b)
        #expect(selectedB.editTarget(at: 5) == .clip("b"))
        #expect(selectedB.resolve(at: 9) == a, "the selection only wins where it contains the time")
        #expect(selectedB.editTarget(at: 9) == .clip("a"))

        // A selected id that names no clip changes nothing
        #expect(timeline(entries, selected: "zzz").resolve(at: 7) == a)
    }

    @Test("a clip without its own view follows the file default, and is still the edit target")
    func nilView() {
        let t = timeline([Entry(id: "a", start: 0, end: 10, path: nil), Entry(id: "b", start: 4, end: 8, path: .init(b))])
        #expect(t.resolve(at: 2) == fileDefault)
        #expect(t.editTarget(at: 2) == .clip("a"))
        #expect(t.resolve(at: 5) == fileDefault, "a keeps the time; its nil means the file default, not 'skip me'")
        #expect(t.editTarget(at: 5) == .clip("a"))
        // Selecting the later clip is the only way its own path wins while a still covers
        let selectedB = timeline(
            [Entry(id: "a", start: 0, end: 10, path: .init(a)), Entry(id: "b", start: 4, end: 8, path: nil)],
            selected: "b"
        )
        #expect(selectedB.resolve(at: 5) == fileDefault)
        #expect(selectedB.editTarget(at: 5) == .clip("b"))
    }

    @Test("resolving the edit target gives the view the drag will replace, and the two agree everywhere")
    func agreement() {
        let entries = [Entry(id: "a", start: 0, end: 10, path: .init(a)), Entry(id: "b", start: 4, end: 8, path: nil), Entry(id: "c", start: 7, end: 9, path: .init(c))]
        let t = timeline(entries, selected: "b")
        for time in stride(from: -1.0, through: 11, by: 0.5) {
            let target = t.editTarget(at: time)
            let expected: SphericalView = switch target {
            case .fileDefault: fileDefault
            case let .clip(id): entries.first { $0.id == id }?.path?.view(at: time) ?? fileDefault
            }
            #expect(t.resolve(at: time) == expected, "time \(time)")
        }
    }

    @Test("committing a view to the target writes the clip or the default")
    func commit() {
        var t = timeline([Entry(id: "a", start: 0, end: 10, path: nil)])
        t.setView(c, for: .clip("a"))
        #expect(t.entries[0].path == SphericalViewPath(c))
        t.setView(b, for: .fileDefault)
        #expect(t.defaultPath == SphericalViewPath(b))
        t.setView(a, for: .clip("missing"))
        #expect(t.entries.map(\.path) == [SphericalViewPath(c)] && t.defaultPath == SphericalViewPath(b), "an unknown clip changes nothing")
    }

    // MARK: - Paths

    /// a at 0 easing to b at 10, holding after.
    private var moving: SphericalViewPath {
        SphericalViewPath(keys: [
            .init(time: 0, view: a, easesToNext: true),
            .init(time: 10, view: b, easesToNext: false),
        ])!
    }

    @Test("a constant path resolves exactly as its view")
    func constantPathIsTheView() {
        let t = timeline([Entry(id: "a", start: 2, end: 4, path: .init(a))])
        for time in [0.0, 2, 3.9, 4, 100] {
            #expect(t.resolve(at: time) == (time >= 2 && time < 4 ? a : fileDefault), "time \(time)")
        }
    }

    @Test("a moving path is read at the time: in its clip, and as the file's path outside clips")
    func movingPathsResolvePerTime() {
        let clip = timeline([Entry(id: "m", start: 0, end: 10, path: moving)])
        #expect(clip.resolve(at: 0) == moving.view(at: 0))
        #expect(clip.resolve(at: 5) == moving.view(at: 5))
        #expect(clip.resolve(at: 5) != clip.resolve(at: 2), "the view moves inside the clip")
        #expect(clip.resolve(at: 20) == fileDefault)

        let file = Timeline(entries: [Entry(id: "s", start: 4, end: 6, path: .init(c))], defaultPath: moving)
        #expect(file.resolve(at: 2) == moving.view(at: 2))
        #expect(file.resolve(at: 5) == c, "a clip's own path covers the file's")
        #expect(file.resolve(at: 8) == moving.view(at: 8))
        #expect(file.path(at: 5) == SphericalViewPath(c) && file.path(at: 8) == moving)
    }

    @Test("the point edit sets the view at a time on the target's path; a constant path turns whole")
    func pointEdit() {
        var t = timeline([Entry(id: "a", start: 0, end: 10, path: .init(a)), Entry(id: "f", start: 20, end: 30, path: nil)])
        t.setView(c, at: 5, for: .clip("a"))
        #expect(t.entries[0].path == SphericalViewPath(c), "a constant path turns as a whole")

        t.defaultPath = moving
        t.setView(c, at: 5, for: .fileDefault)
        #expect(t.defaultPath == moving.setting(c, at: 5))
        #expect(t.resolve(at: 5) == SphericalViewPath.stored(c), "the picture at the time is the edited view")
        #expect(t.defaultPath.view(at: 0) == a, "the rest of the motion stays")

        t.defaultPath = moving
        t.setView(b, at: 25, for: .clip("f"))
        #expect(t.entries[1].path == moving.setting(b, at: 25), "a clip without a path starts from the file's")
        #expect(t.defaultPath == moving, "and the file's path does not move")

        let before = t
        t.setView(c, at: 5, for: .clip("missing"))
        #expect(t == before, "an unknown clip changes nothing")
    }

    // MARK: - Paused at a clip's end

    private func holding(_ t: Timeline, tolerance: Double = 1.0 / 30) -> Timeline {
        var held = t
        held.endHoldTolerance = tolerance
        return held
    }

    @Test("paused, a playhead parked just past a clip's end belongs to that clip, for the view and for a drag")
    func endHoldClaimsTheParkedPlayhead() {
        let t = timeline([Entry(id: "a", start: 2, end: 4, path: .init(a))])
        #expect(t.editTarget(at: 4) == .fileDefault, "playing through the end still leaves the clip")
        let held = holding(t)
        #expect(held.editTarget(at: 4) == .clip("a"))
        #expect(held.resolve(at: 4) == a)
        #expect(held.editTarget(at: 4 + 1.0 / 30) == .clip("a"), "within one frame")
        #expect(held.editTarget(at: 4.1) == .fileDefault, "further on it is outside again")
        #expect(held.editTarget(at: 1.99) == .fileDefault, "before a start is not an end")
    }

    @Test("the hold yields to a clip that covers the playhead, and picks the first clip ending there")
    func endHoldYieldsToCoveringClips() {
        let covered = holding(timeline([
            Entry(id: "a", start: 2, end: 4, path: .init(a)),
            Entry(id: "b", start: 3, end: 8, path: .init(b)),
        ]), tolerance: 0.1)
        #expect(covered.editTarget(at: 4) == .clip("b"), "b covers 4")
        let twoEnds = holding(timeline([
            Entry(id: "late", start: 3, end: 4, path: .init(b)),
            Entry(id: "early", start: 1, end: 4, path: .init(a)),
        ]), tolerance: 0.1)
        #expect(twoEnds.editTarget(at: 4) == .clip("early"))
    }

    @Test("a drag on the held clip writes its path")
    func endHoldDragWritesTheClip() {
        var held = holding(timeline([Entry(id: "a", start: 2, end: 4, path: .init(a))]))
        held.setView(c, at: 4, for: held.editTarget(at: 4))
        #expect(held.resolve(at: 4) == c)
        #expect(held.defaultPath == .init(fileDefault))
    }
}
