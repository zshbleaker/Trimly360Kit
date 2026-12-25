//
//  SphericalRenderSpecTests.swift
//  Trimly360KitTests
//
//  What a 360° file's export renders: every clip through its own view or the
//  file default, at the reframe's size, with the preview's vertical extent kept
//  for a 9:16 / 1:1 frame; which audio a reframed file carries (the ordinary
//  recording, not the SA3D alternate); and the key of a cached still.
//

import CoreMedia
import CryptoKit
import Foundation
import Testing
@testable import Trimly360Kit

@Suite("Spherical render spec")
struct SphericalRenderSpecTests {
    private static let layout = SphericalLayout.equirectangular(.full)

    @Test("a clip exports through its own path, a clip without one through the file's")
    func clipPath() {
        let fileDefault = SphericalView(yawDegrees: 40, pitchDegrees: 5, fovDegrees: 80)
        let spec = SphericalRenderSpec(layout: Self.layout, defaultView: fileDefault, exportMode: .default)
        #expect(spec.defaultPath == SphericalViewPath(fileDefault))
        let own = SphericalViewPath(SphericalView(yawDegrees: -120, pitchDegrees: -30, fovDegrees: 60))
        #expect(spec.path(forClipPath: own) == own)
        #expect(spec.path(forClipPath: nil) == SphericalViewPath(fileDefault))
        // Normalized, as every stored view is
        let wrapped = SphericalViewPath(SphericalView(yawDegrees: 540, fovDegrees: 400))
        #expect(spec.path(forClipPath: wrapped).view(at: 3) == SphericalView(yawDegrees: 180, fovDegrees: 300))
    }

    @Test("the export projection of a 16:9 reframe is the clip's view; a narrower frame narrows the FOV, past the gesture clamp")
    func exportProjection() throws {
        let view = SphericalView(yawDegrees: 10, pitchDegrees: 20, fovDegrees: 60)
        let landscape = SphericalRenderSpec(layout: Self.layout, defaultView: SphericalView(), exportMode: .default)
        #expect(landscape.exportProjection(view) == .viewport(view))
        let portrait = SphericalRenderSpec(layout: Self.layout, defaultView: SphericalView(), exportMode: .reframed(aspect: .portrait9x16))
        let narrowed = portrait.exportProjection(view)
        guard case let .viewport(shown, scale) = narrowed else {
            Issue.record("a viewport export is a viewport")
            return
        }
        #expect(shown == view, "the framed view is untouched")
        #expect(abs(scale - (9.0 / 16) / (16.0 / 9)) < 1e-12)
        let expected = 2 * atan(tan(30 * Double.pi / 180) * (9.0 / 16) / (16.0 / 9)) * 180 / .pi
        let projection = try #require(narrowed.viewportProjection)
        #expect(abs(projection.horizontalFOVDegrees - expected) < 1e-9)
        #expect(projection.horizontalFOVDegrees < SphericalView.fovRange.lowerBound, "≈ 20.7°: below the 30° a gesture may reach, and kept")
    }

    @Test("a fisheye reframed 9:16 is the centre of the 16:9 fisheye: same projection, narrower plane")
    func exportProjectionFisheye() throws {
        let view = SphericalView(yawDegrees: 0, pitchDegrees: -90, fovDegrees: 280)
        let portrait = SphericalRenderSpec(layout: Self.layout, defaultView: SphericalView(), exportMode: .reframed(aspect: .portrait9x16))
        let narrowed = try #require(portrait.exportProjection(view).viewportProjection)
        #expect(narrowed.xi == view.projection.xi)
        #expect(Approx.equal(narrowed.halfWidth, view.projection.halfWidth * (9.0 / 16) / (16.0 / 9), tolerance: 1e-12))
    }

    @Test("scaling the plane's half width: 1 leaves the projection, a smaller scale narrows it, nonsense is ignored; the equirectangular has none")
    func tangentScale() throws {
        let view = SphericalView(yawDegrees: 0, pitchDegrees: 0, fovDegrees: 90)
        #expect(SphericalOutputProjection.viewport(view, halfWidthScale: 1).viewportProjection == view.projection)
        let half = try #require(SphericalOutputProjection.viewport(view, halfWidthScale: 0.5).viewportProjection)
        #expect(abs(half.horizontalFOVDegrees - 2 * atan(0.5) * 180 / .pi) < 1e-9)
        #expect(SphericalOutputProjection.viewport(view, halfWidthScale: 0).viewportProjection == view.projection)
        #expect(SphericalOutputProjection.viewport(view, halfWidthScale: .nan).viewportProjection == view.projection)
        #expect(SphericalOutputProjection.equirectangular.viewportProjection == nil)
    }

    @Test("the render size is the export mode's")
    func renderSize() {
        let spec = SphericalRenderSpec(layout: Self.layout, defaultView: SphericalView(), exportMode: .reframed(aspect: .square))
        #expect(spec.renderSize == RenderSize(width: 3840, height: 3840))
    }

    @Test("a reframed export carries the ordinary recording and drops the SA3D alternate; an alternate alone stays")
    func exportedAudio() {
        // GoPro MAX: AAC stereo id 2 and the four-channel in32 id 7, both enabled
        let gopro = [SphericalAudioTrack(trackID: 2, isAmbisonic: false), SphericalAudioTrack(trackID: 7, isAmbisonic: true)]
        #expect(SphericalRenderSpec.exportedAudioTrackIDs(gopro) == [2])
        #expect(SphericalRenderSpec.exportedAudioTrackIDs([SphericalAudioTrack(trackID: 7, isAmbisonic: true)]) == [7])
        let plain = [SphericalAudioTrack(trackID: 3, isAmbisonic: false), SphericalAudioTrack(trackID: 4, isAmbisonic: false)]
        #expect(SphericalRenderSpec.exportedAudioTrackIDs(plain) == [3, 4])
        #expect(SphericalRenderSpec.exportedAudioTrackIDs([]).isEmpty)
    }

    @Test("playback leaves out an enabled SA3D alternate beside an enabled ordinary recording")
    func playedAudio() {
        func played(_ tracks: [SphericalAudioTrack]) -> [CMPersistentTrackID] {
            SphericalComposition.keptAudioTrackIDs(tracks, for: .played)
        }
        // GoPro MAX: AAC stereo id 2 and the four-channel in32 id 7, both enabled.
        #expect(played([SphericalAudioTrack(trackID: 2, isAmbisonic: false), SphericalAudioTrack(trackID: 7, isAmbisonic: true)]) == [2])
        // A disabled ordinary track is kept, disabled; the SA3D one goes all the same.
        #expect(played([
            SphericalAudioTrack(trackID: 2, isAmbisonic: false), SphericalAudioTrack(trackID: 3, isAmbisonic: false, isEnabled: false),
            SphericalAudioTrack(trackID: 7, isAmbisonic: true),
        ]) == [2, 3])
        // Nothing ordinary is heard: the alternate is what plays, so it stays.
        #expect(played([SphericalAudioTrack(trackID: 7, isAmbisonic: true)]) == [7])
        #expect(played([
            SphericalAudioTrack(trackID: 2, isAmbisonic: false, isEnabled: false), SphericalAudioTrack(trackID: 7, isAmbisonic: true),
        ]) == [2, 7])
        let plain = [SphericalAudioTrack(trackID: 3, isAmbisonic: false), SphericalAudioTrack(trackID: 4, isAmbisonic: false, isEnabled: false)]
        #expect(played(plain) == [3, 4])
        #expect(SphericalComposition.keptAudioTrackIDs(plain, for: .none).isEmpty)
    }

    @Test("a whole-sphere export writes projection metadata; its screenshots are the default 16:9 reframe")
    func sphereScreenshotsReframe() {
        let sphere = SphericalRenderSpec(layout: Self.layout, defaultView: SphericalView(yawDegrees: 30), exportMode: .equirectangular(size: EquirectangularSize(width: 7680)))
        #expect(sphere.writesProjection)
        #expect(sphere.forScreenshot.exportMode == .default)
        #expect(sphere.forScreenshot.defaultPath == sphere.defaultPath && sphere.forScreenshot.layout == sphere.layout)
        #expect(!sphere.forScreenshot.writesProjection)
        let portrait = SphericalRenderSpec(layout: Self.layout, defaultView: SphericalView(), exportMode: .reframed(aspect: .portrait9x16))
        #expect(!portrait.writesProjection)
        #expect(portrait.forScreenshot == portrait, "a reframe's screenshot keeps its frame")
    }

    // MARK: - Still cache key

    /// A GoPro layout told apart by its start gravity (`samples` and `tilt`
    /// stand in for two recordings' first GRAV samples).
    private static func goPro(samples: Int, tilt: Double = 0) -> SphericalLayout {
        var geometry = GoProEACGeometry(trackWidth: 4096, trackHeight: 1344)
        geometry.startDown = Vec3(tilt, -1, 0.001 * Double(samples))
        return .goProEAC(geometry, faceTracks: FaceTrackPair(first: 1, second: 6))
    }

    /// The key as it is spelt: stored stills are found by it, so memoizing must
    /// not change a character.
    private static func encodedKey(_ layout: SphericalLayout) throws -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        encoder.nonConformingFloatEncodingStrategy = .convertToString(
            positiveInfinity: "Infinity", negativeInfinity: "-Infinity", nan: "NaN"
        )
        let digest = SHA256.hash(data: try encoder.encode(layout))
        return "still-front-v2:" + digest.map { String(format: "%02x", $0) }.joined()
    }

    @Test("equal layouts give equal still keys, different layouts different ones, spelt as documented")
    func stillKeyIdentity() throws {
        let layout = Self.goPro(samples: 600)
        let a = SphericalFrameSpec(layout: layout).cacheKey
        let b = SphericalFrameSpec(layout: Self.goPro(samples: 600)).cacheKey
        #expect(a == b)
        #expect(a == (try Self.encodedKey(layout)))
        #expect(a != SphericalFrameSpec(layout: Self.goPro(samples: 600, tilt: 0.1)).cacheKey)
        #expect(a != SphericalFrameSpec(layout: Self.goPro(samples: 599)).cacheKey)
        #expect(a != SphericalFrameSpec(layout: Self.layout).cacheKey)
        #expect(SphericalFrameSpec(layout: Self.layout).cacheKey == (try Self.encodedKey(Self.layout)))
    }

    @Test("a layout's still key is encoded once, however many specs ask for it")
    func stillKeyEncodedOnce() {
        let memo = SphericalStillKeyMemo()
        let layout = Self.goPro(samples: 600)
        let first = memo.key(for: layout)
        for _ in 0..<10 { #expect(memo.key(for: Self.goPro(samples: 600)) == first) }
        #expect(memo.encodings == 1)
        #expect(memo.key(for: Self.layout) != first)
        #expect(memo.encodings == 2)
    }

    @Test("the memo stays bounded and drops the least recently used layout, not everything")
    func stillKeyMemoBounded() {
        let memo = SphericalStillKeyMemo(capacity: 2)
        let layouts = (0..<3).map { Self.goPro(samples: 10 + $0) }
        let keys = layouts.map { memo.key(for: $0) }
        #expect(memo.count == 2, "one entry left to make room, not a clean slate")
        #expect(memo.key(for: layouts[2]) == keys[2])
        #expect(Set(keys).count == 3)
    }

    @Test("a layout asked for again survives overflow; the one nobody asked for is the one dropped")
    func stillKeyMemoKeepsTheRecentlyUsed() {
        let memo = SphericalStillKeyMemo(capacity: 2)
        let a = Self.goPro(samples: 10), b = Self.goPro(samples: 11), c = Self.goPro(samples: 12)
        _ = memo.key(for: a)
        _ = memo.key(for: b)
        _ = memo.key(for: a)    // a is now the most recently used
        _ = memo.key(for: c)    // overflow: b goes
        #expect(memo.encodings == 3)
        _ = memo.key(for: a)
        #expect(memo.encodings == 3, "a survived the overflow")
        _ = memo.key(for: c)
        #expect(memo.encodings == 3, "c is the newest")
        _ = memo.key(for: b)
        #expect(memo.encodings == 4, "b was the least recently used and had to be encoded again")
    }
}
