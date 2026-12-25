//
//  ViewAPITests.swift
//  PublicAPITests
//
//  Looking around in a video: views, paths, clips, recording a drag, and what an
//  export renders, with a plain `import`.
//

import TrimlyMediaKit
import Foundation
import Testing
import Trimly360Kit

struct ViewAPITests {
    private let size = RenderSize(width: 3840, height: 1920)

    @Test func aViewStaysInRange() {
        let view = SphericalView(yawDegrees: 270, pitchDegrees: 100, fovDegrees: 10).normalized
        #expect(view.yawDegrees == -90 && view.pitchDegrees == 90 && view.fovDegrees == SphericalView.fovRange.lowerBound)
        #expect(SphericalView() == .front && SphericalView().fovDegrees == SphericalView.defaultFOV)
        #expect(SphericalView.presets == [.front, .back, .left, .right, .up, .down])
    }

    @Test func aPathMovesThroughItsKeys() throws {
        let path = try #require(SphericalViewPath(keys: [
            .init(time: 0, view: .front, easesToNext: true), .init(time: 2, view: .right, easesToNext: false),
        ]))
        #expect(path.view(at: 1).yawDegrees == 45 && path.view(at: 9) == .right && !path.isConstant)
        #expect(path.keys.map(\.time) == [0, 2] && path.keys[0].easesToNext && path.keys[1].view == .right)
        #expect(path.setting(.up, at: 1).view(at: 1) == .up)
        #expect(path.slice(1...2).view(at: 0).yawDegrees == 45)
        #expect(SphericalViewPath(.left).setting(.up, at: 1) == SphericalViewPath(.up))
        #expect(SphericalViewPath(.left).laterKeysLost(from: path) == 1)
        #expect(SphericalViewPath.fitting([path], otherKeys: 0) == [path])
        var budget = SphericalViewPath.KeyBudget.default
        #expect(budget == .init() && budget.keysPerPath == 2_000 && budget.keysPerFile == 6_000 && budget.minimumKeysPerPath == 200)
        budget.keysPerPath = 1
        // A path keeps its ends, whatever the limit.
        #expect(SphericalViewPath.fitting([path], otherKeys: 0, budget: budget) == [path])
        #expect(SphericalViewPath(keys: []) == nil)
    }

    @Test func clipsLookTheirOwnWay() {
        var timeline = SphericalViewTimeline<Int>(
            entries: [.init(id: 1, start: 0, end: 4, path: .init(.left)), .init(id: 2, start: 3, end: 6, path: nil)],
            defaultPath: .init(.front), selectedID: 2
        )
        #expect(timeline.entries.count == 2 && timeline.selectedID == 2)
        #expect(timeline.resolve(at: 1) == .left && timeline.resolve(at: 3.5) == .front && timeline.resolve(at: 9) == .front)
        #expect(timeline.editTarget(at: 3.5) == .clip(2) && timeline.editTarget(at: 9) == .fileDefault)
        #expect(timeline.path(over: 0...1) == .init(.left))
        timeline.endHoldTolerance = 0.1
        #expect(timeline.editTarget(at: 6.05) == .clip(2))
        let first = timeline.entries[0]
        #expect(first.id == 1 && first.start == 0 && first.end == 4 && first.path == .init(.left))
        #expect(timeline.defaultPath == .init(.front))

        var edited = timeline
        edited.setPath(.init(.up), for: .clip(2))
        #expect(edited.changedPaths(since: timeline) == [.clip(2): .init(.up)] && edited.path(for: .clip(2)) == .init(.up))
        let command = timeline.recording([.init(time: 9, view: .back)], kind: .discrete)
        #expect(command.resolve(at: 10) == .back)
    }

    @Test func clipsAreKnownByTheCallersIds() throws {
        struct Clip: Identifiable { let id: String }
        let live = LiveSphericalView<Clip.ID>()
        live.timeline = SphericalViewTimeline(
            entries: [.init(id: "intro", start: 0, end: 4, path: .init(.left))], defaultPath: .init(.front)
        )
        #expect(live.editTarget(at: 1) == .clip("intro") && live.editTarget(at: 5) == .fileDefault)
        live.draft = .recording(.right)
        for frame in 0...30 { live.recordShown(.right, at: 1 + Double(frame) / 30) }
        let recording = try #require(live.finishRecording(committing: true))
        let changes: SphericalPathChanges<Clip.ID> = recording.after.changedPaths(since: recording.before)
        #expect(Array(changes.keys) == [.clip("intro")])
    }

    @Test func aDragWhilePausedAndWhilePlaying() throws {
        let live = LiveSphericalView()
        #expect(live.view(at: 0) == .front && live.motion == nil && live.draft == nil)
        #expect(type(of: live) == LiveSphericalView<Never>.self, "no clips, and no id type written")
        live.draft = .point(.left, on: live.editTarget(at: 1), at: 1)
        #expect(live.view(at: 1) == .left && !live.isRecording && live.draft?.isRecording == false)
        live.commitDraft()
        #expect(live.timeline.resolve(at: 1) == .left)

        live.draft = .recording(.right)
        for frame in 0...30 { live.recordShown(.right, at: 2 + Double(frame) / 30) }
        #expect(live.isRecording && live.view(at: 0) == .right)
        let recording = try #require(live.finishRecording(committing: true))
        #expect(recording.before != recording.after && live.timeline == recording.after)
        #expect(live.view(at: 1) == .left && live.view(at: 2.5) == .right)
        #expect(live.finishRecording(committing: false) { timeline, _ in timeline } == nil)
        #expect(LiveSphericalView(SphericalViewPath(.up)).view(at: 5) == .up)
    }

    @Test func whatAnExportRenders() throws {
        let layout = SphericalLayout.equirectangular(.full)
        let sphere = SphericalExportMode.defaultEquirectangularSize(for: layout, videoTrackSize: size)
        #expect(sphere.width == 3840 && sphere.height == 1920)
        let mode = SphericalExportMode.default.resolvingResolution(sphereWidth: sphere.width)
        #expect(mode == .reframed(aspect: .landscape16x9, resolution: .hd1080) && mode.reframedAspect == .landscape16x9)
        #expect(mode.exportRenderSize == RenderSize(width: 1920, height: 1080) && SphericalExportMode.previewRenderSize == mode.exportRenderSize)
        #expect(mode.renderSize(longEdgeLimit: 1280).height == 720 && mode.viewportTangentScale == 1)
        #expect(ReframedAspect.square.viewportTangentScale == 9.0 / 16)
        let feed = try #require(ReframedAspect(width: 1080, height: 1350))
        #expect(feed.width == 4 && feed.height == 5 && feed.rawValue == "4x5" && ReframedAspect(rawValue: "4x5") == feed)
        #expect(ReframedAspect.portrait9x16.rawValue == "portrait9x16" && ReframedAspect(width: 1, height: 5) == nil)
        let tall = try #require(ReframedResolution(longEdge: 1350))
        #expect(tall.longEdge == 1350 && tall.rawValue == "1350" && ReframedResolution(rawValue: "1350") == tall)
        #expect(ReframedResolution.hd1080.longEdge == 1920 && ReframedResolution.qhd1440.longEdge == 2560)
        #expect(ReframedResolution(longEdge: 1351) == nil && ReframedAspect.landscape16x9.viewportTangentScale == 1)
        let offered: [ReframedResolution] = [tall, .uhd2160]
        #expect(SphericalExportMode.reframed(aspect: feed).resolvingResolution(sphereWidth: 3840, among: offered)
            == .reframed(aspect: feed, resolution: tall))
        let whole = SphericalExportMode.equirectangular(size: .init(width: 7680))
        #expect(whole.isEquirectangular && whole.fitting(maximumEquirectangularWidth: 4096) == .equirectangular(size: .init(width: 3840)))
        #expect(SphericalExportMode.equirectangularChoices(default: sphere, maximumWidth: 1000) == [.init(width: 1000)])
        #expect(SphericalExportMode.standardEquirectangularWidths.contains(3840))

        var spec = SphericalRenderSpec(
            layout: layout, defaultPath: .init(.front), exportMode: mode, sphereWidth: sphere.width, stabilization: .init(stabilize: true)
        )
        #expect(spec.renderSize == mode.exportRenderSize && !spec.writesProjection && spec.motion == nil)
        #expect(spec.layout == layout && spec.defaultPath == .init(.front) && spec.stabilization.stabilize && spec.motionData == nil)
        #expect(spec.path(forClipPath: nil) == spec.defaultPath && spec.path(forClipPath: .init(.up)) == .init(.up))
        // A stitched picture has no telemetry to read, so what was asked for stays missing.
        #expect(!spec.awaitsMotionData && spec.lacksMotionCorrection(over: [0...1]))
        spec.exportMode = whole
        #expect(spec.writesProjection && spec.forScreenshot.exportMode == mode)
        #expect(spec.frameSpec.layout == layout && spec.frameSpec.cacheKey.hasPrefix("still-"))
        #expect(!SphericalAudioTrack.isAmbisonic(extensions: [:]))
    }

    @Test func steadyingAPicture() throws {
        let tracks = [SphericalVideoTrack(id: 1, width: 4096, height: 1344), .init(id: 6, width: 4096, height: 1344)]
        let layout = try #require(try SphericalProbeRequest(pathExtension: "360", videoTracks: tracks)
            .inspect(reading: MediaDataSource(Data())).layout)
        var settings = SphericalStabilization.default
        #expect(!settings.stabilize && settings.horizonLock == nil && settings.isLayoutDefault(for: layout))
        #expect(!SphericalStabilization.levelsByDefault(layout) && !settings.needsMotionData(for: layout))
        settings.horizonLock = true
        #expect(settings.resolvedHorizonLock(for: layout) && settings.needsMotionData(for: layout))
        #expect(SphericalMotionCorrection.resolve(settings, layout: layout, data: nil) == nil)
        let gravity = try #require(GoProGravityTimeline(cleanSamples: [.init(time: 0, down: Vec3(0, -1, 0))], isTruncated: false))
        let live = LiveSphericalView(motion: SphericalMotionCorrection.resolve(settings, layout: layout, data: .init(track: nil, gravity: gravity)))
        #expect(live.motion == nil, "gravity alone does not give this file an attitude")
    }
}
