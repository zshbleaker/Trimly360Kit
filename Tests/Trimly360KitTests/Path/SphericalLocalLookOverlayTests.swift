//
//  SphericalLocalLookOverlayTests.swift
//  Trimly360KitTests
//
//  The look that is not an edit: where no clip is, the picture shows a local
//  path; a viewer's own look inside a clip shows in place of the clip's. The
//  overlay must not move what any clip shows by itself.
//

import Foundation
import Testing
@testable import Trimly360Kit

@Suite("Spherical local look overlay")
struct SphericalLocalLookOverlayTests {
    private let a = UUID()
    private let b = UUID()

    private var timeline: SphericalViewTimeline<UUID> {
        SphericalViewTimeline(
            entries: [
                .init(id: a, start: 0, end: 5, path: .init(.back)),
                .init(id: b, start: 10, end: 15, path: nil),
            ],
            defaultPath: .init(.left)
        )
    }

    @Test("with nothing local, the picture is the file's, and a clip that follows the file shows the file's path as its own")
    func emptyOverlay() {
        let shown = timeline.overlaid(by: SphericalLocalLook())
        for time in stride(from: 0.0, to: 20, by: 0.5) {
            #expect(shown.resolve(at: time) == timeline.resolve(at: time), "t=\(time)")
        }
        #expect(shown.entries[1].path == .init(.left))
        #expect(shown.editTarget(at: 12) == .clip(b))
    }

    @Test("the outside look shows only where no clip is — a clip that follows the file keeps the file's view")
    func outsideLookStaysOutside() {
        var local = SphericalLocalLook<UUID>()
        local.outsideClips = .init(.right)
        let shown = timeline.overlaid(by: local)
        #expect(shown.resolve(at: 7) == .right)
        #expect(shown.resolve(at: 30) == .right)
        #expect(shown.resolve(at: 2) == .back)
        #expect(shown.resolve(at: 12) == .left, "a clip following the file is not swung by a look outside it")
        #expect(shown.path(for: .fileDefault) == .init(.right))
    }

    @Test("a local clip view shows in place of the clip's own; one for a clip that is gone is ignored")
    func clipOverride() {
        var local = SphericalLocalLook<UUID>()
        local.clips[a] = .init(.right)
        local.clips[UUID()] = .init(.left)
        let shown = timeline.overlaid(by: local)
        #expect(shown.resolve(at: 2) == .right)
        #expect(shown.resolve(at: 12) == .left)
        #expect(shown.entries.count == 2)
    }

    @Test("a gesture's paths: the outside one is always local, a clip's only when asked; the rest come back to commit")
    func absorb() {
        let changes: [SphericalViewTimeline<UUID>.Target: SphericalViewPath] = [
            .fileDefault: .init(.right),
            .clip(a): .init(.left),
        ]
        var editable = SphericalLocalLook<UUID>()
        let left = editable.absorb(changes, clipsToo: false)
        #expect(editable.outsideClips == .init(.right))
        #expect(editable.clips.isEmpty)
        #expect(left == [.clip(a): .init(.left)])

        var readOnly = SphericalLocalLook<UUID>()
        #expect(readOnly.absorb(changes, clipsToo: true).isEmpty)
        #expect(readOnly.clips[a] == .init(.left))
    }

    @Test("the double tap outside clips always answers — the local look has nothing to protect")
    func outsideResetAlwaysAnswers() throws {
        let moving = try #require(SphericalViewPath(keys: [
            .init(time: 1, view: .front, easesToNext: true),
            .init(time: 2, view: .back, easesToNext: true),
        ]))
        #expect(SphericalLookGesture<UUID>.reset(for: .fileDefault, path: moving) == .defaultToFront)
        #expect(SphericalLookGesture<UUID>.reset(for: .clip(a), path: moving) == nil, "a clip's recorded motion still needs the menu")
    }
}
