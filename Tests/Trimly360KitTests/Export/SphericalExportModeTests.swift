//
//  SphericalExportModeTests.swift
//  Trimly360KitTests
//
//  The two export modes of a spherical file: a reframed flat video, whose long
//  edge is the caller's limit, or the whole sphere as a 2:1 equirectangular
//  picture whose default size follows the lens side.
//

import Foundation
import Testing
@testable import Trimly360Kit

@Suite("Spherical export mode")
struct SphericalExportModeTests {
    @Test("the default is a 16:9 reframe")
    func defaultMode() {
        #expect(SphericalExportMode.default == .reframed(aspect: .landscape16x9))
        #expect(ReframedAspect.landscape16x9.ratio == 16.0 / 9)
        #expect(ReframedAspect.portrait9x16.ratio == 9.0 / 16)
        #expect(ReframedAspect.square.ratio == 1)
    }

    @Test("a reframe puts the caller's limit on the long edge and keeps the size even")
    func reframedSize() {
        #expect(SphericalExportMode.reframed(aspect: .landscape16x9).renderSize(longEdgeLimit: 3840) == RenderSize(width: 3840, height: 2160))
        #expect(SphericalExportMode.reframed(aspect: .portrait9x16).renderSize(longEdgeLimit: 3840) == RenderSize(width: 2160, height: 3840))
        #expect(SphericalExportMode.reframed(aspect: .square).renderSize(longEdgeLimit: 1920) == RenderSize(width: 1920, height: 1920))
        // 1080 / 16 * 9 = 607.5 → 608, even
        #expect(SphericalExportMode.reframed(aspect: .landscape16x9).renderSize(longEdgeLimit: 1080) == RenderSize(width: 1080, height: 608))
        #expect(SphericalExportMode.reframed(aspect: .landscape16x9).renderSize(longEdgeLimit: 0) == RenderSize(width: 2, height: 2))
    }

    @Test("an equirectangular export is its own size, 2:1 and even, whatever the limit")
    func equirectangularSize() {
        let size = EquirectangularSize(width: 7680)
        #expect(size.height == 3840)
        #expect(EquirectangularSize(width: 4097) == EquirectangularSize(width: 4096))
        #expect(EquirectangularSize(width: 1) == EquirectangularSize(width: 2))
        #expect(SphericalExportMode.equirectangular(size: size).renderSize(longEdgeLimit: 1920) == RenderSize(width: 7680, height: 3840))
    }

    @Test("the sphere of a file: twice the lens side for a fisheye pair, 4F × 2F for GoPro EAC, the source for stitched")
    func defaultEquirectangular() {
        let twoTracks = SphericalLayout.dualFisheye(.twoTracks(lens0: 1, lens1: 2), Insta360Calibration.nominalX3(frameSquare: 3840))
        #expect(SphericalExportMode.defaultEquirectangularSize(for: twoTracks, videoTrackSize: RenderSize(width: 3840, height: 3840)) == EquirectangularSize(width: 7680))
        #expect(SphericalExportMode.defaultEquirectangularSize(for: twoTracks, videoTrackSize: RenderSize(width: 2880, height: 2880)) == EquirectangularSize(width: 5760))
        // X3: both lenses side by side in one 5760 × 2880 track — each lens is the track's height
        let sideBySide = SphericalLayout.dualFisheye(.sideBySide(trackID: 1), Insta360Calibration.nominalX3(frameSquare: 2880))
        #expect(SphericalExportMode.defaultEquirectangularSize(for: sideBySide, videoTrackSize: RenderSize(width: 5760, height: 2880)) == EquirectangularSize(width: 5760))
        // MAX: face 1344 → 5376 × 2688 (GoPro's own "5.6K"), not the 4096-wide face strip
        let eac = SphericalLayout.goProEAC(GoProEACGeometry(trackWidth: 4096, trackHeight: 1344), faceTracks: FaceTrackPair(first: 1, second: 6))
        #expect(SphericalExportMode.defaultEquirectangularSize(for: eac, videoTrackSize: RenderSize(width: 4096, height: 1344)) == EquirectangularSize(width: 5376))
        let stitched = SphericalLayout.equirectangular(.full)
        #expect(SphericalExportMode.defaultEquirectangularSize(for: stitched, videoTrackSize: RenderSize(width: 1920, height: 960)) == EquirectangularSize(width: 1920))
        #expect(SphericalExportMode.defaultEquirectangularSize(for: stitched, videoTrackSize: RenderSize(width: 0, height: 0)) == EquirectangularSize(width: 3840), "a degenerate source falls back on 4K")
        #expect(SphericalExportMode.defaultEquirectangularSize(for: twoTracks, videoTrackSize: RenderSize(width: 0, height: 0)) == EquirectangularSize(width: 3840))
    }

    @Test("a reframe is composed with a 3840 long edge")
    func reframedLongEdge() {
        #expect(SphericalExportMode.reframedLongEdge == 3840)
        #expect(SphericalExportMode.default.exportRenderSize == RenderSize(width: 3840, height: 2160))
        #expect(SphericalExportMode.reframed(aspect: .portrait9x16).exportRenderSize == RenderSize(width: 2160, height: 3840))
        #expect(SphericalExportMode.reframed(aspect: .square).exportRenderSize == RenderSize(width: 3840, height: 3840))
        #expect(SphericalExportMode.equirectangular(size: EquirectangularSize(width: 5760)).exportRenderSize == RenderSize(width: 5760, height: 2880))
    }

    @Test("a reframe keeps the preview's vertical extent: 16:9 is what was framed, 9:16 and 1:1 its centre")
    func viewportTangentScale() {
        #expect(SphericalExportMode.default.viewportTangentScale == 1)
        #expect(abs(SphericalExportMode.reframed(aspect: .portrait9x16).viewportTangentScale - (9.0 / 16) / (16.0 / 9)) < 1e-12)
        #expect(abs(SphericalExportMode.reframed(aspect: .square).viewportTangentScale - 9.0 / 16) < 1e-12)
        #expect(SphericalExportMode.equirectangular(size: EquirectangularSize(width: 3840)).viewportTangentScale == 1)
    }

    @Test("the choices offered run from the default down through the standard widths")
    func choices() {
        #expect(SphericalExportMode.equirectangularChoices(default: EquirectangularSize(width: 7680)).map(\.width) == [7680, 5760, 3840])
        #expect(SphericalExportMode.equirectangularChoices(default: EquirectangularSize(width: 4096)).map(\.width) == [4096, 3840])
        #expect(SphericalExportMode.equirectangularChoices(default: EquirectangularSize(width: 2048)).map(\.width) == [2048])
        #expect(SphericalExportMode.equirectangularChoices(default: EquirectangularSize(width: 5760)).map(\.width) == [5760, 3840])
        #expect(SphericalExportMode.equirectangularChoices(default: EquirectangularSize(width: 5376)).map(\.width) == [5376, 3840])
    }

    @Test("the choices stop at the widest picture the hardware encoder takes")
    func choicesUnderTheEncoderLimit() {
        let x5 = EquirectangularSize(width: 7680)
        #expect(SphericalExportMode.equirectangularChoices(default: x5, maximumWidth: 8192).map(\.width) == [7680, 5760, 3840])
        #expect(SphericalExportMode.equirectangularChoices(default: x5, maximumWidth: 7680).map(\.width) == [7680, 5760, 3840])
        // An encoder that refuses 8K: the default drops out, the standard widths below it stay
        #expect(SphericalExportMode.equirectangularChoices(default: x5, maximumWidth: 6000).map(\.width) == [5760, 3840])
        #expect(SphericalExportMode.equirectangularChoices(default: EquirectangularSize(width: 5376), maximumWidth: 5760).map(\.width) == [5376, 3840])
        // Nothing standard fits: the limit itself, even
        #expect(SphericalExportMode.equirectangularChoices(default: x5, maximumWidth: 3001).map(\.width) == [3000])
    }

    @Test("a stored sphere wider than this device's encoder takes is written at the widest choice that fits")
    func fittingTheEncoder() {
        let eight = SphericalExportMode.equirectangular(size: EquirectangularSize(width: 7680))
        #expect(eight.fitting(maximumEquirectangularWidth: 8192) == eight)
        #expect(eight.fitting(maximumEquirectangularWidth: 6000) == .equirectangular(size: EquirectangularSize(width: 5760)))
        #expect(SphericalExportMode.default.fitting(maximumEquirectangularWidth: 2000) == .default, "a reframe has no sphere to fit")
    }

    @Test("only the whole sphere is equirectangular")
    func isEquirectangular() {
        #expect(SphericalExportMode.equirectangular(size: EquirectangularSize(width: 3840)).isEquirectangular)
        #expect(!SphericalExportMode.default.isEquirectangular)
        #expect(!SphericalExportMode.reframed(aspect: .square).isEquirectangular)
    }

    @Test("round-trips through Codable")
    func codable() throws {
        for mode in [SphericalExportMode.reframed(aspect: .portrait9x16), .equirectangular(size: EquirectangularSize(width: 5760))] {
            let data = try JSONEncoder().encode(mode)
            #expect(try JSONDecoder().decode(SphericalExportMode.self, from: data) == mode)
        }
    }

    // MARK: - The known frames, in numbers

    /// One of the named shapes, with everything it gives in literal numbers:
    /// files store their names, so none of this may move.
    struct Known: Sendable, CustomTestStringConvertible {
        let aspect: ReframedAspect
        let tangentScale: Double
        /// Width and height at hd1080, qhd1440 and uhd2160.
        let resolutions: [[Int]]
        /// Width and height for a long edge of 0, 3, 1081, 1280 and 7680.
        let limits: [[Int]]
        /// The narrowest sphere that asks for qhd1440, and for uhd2160.
        let qhd: Int
        let uhd: Int
        var testDescription: String { "\(aspect)" }
    }

    static let known: [Known] = [
        Known(
            aspect: .landscape16x9, tangentScale: 1,
            resolutions: [[1920, 1080], [2560, 1440], [3840, 2160]],
            limits: [[2, 2], [2, 2], [1080, 608], [1280, 720], [7680, 4320]],
            qhd: 6703, uhd: 8937
        ),
        Known(
            aspect: .portrait9x16, tangentScale: 0.31640625,
            resolutions: [[1080, 1920], [1440, 2560], [2160, 3840]],
            limits: [[2, 2], [2, 2], [608, 1080], [720, 1280], [4320, 7680]],
            qhd: 11915, uhd: 15887
        ),
        Known(
            aspect: .square, tangentScale: 0.5625,
            resolutions: [[1920, 1920], [2560, 2560], [3840, 3840]],
            limits: [[2, 2], [2, 2], [1080, 1080], [1280, 1280], [7680, 7680]],
            qhd: 11915, uhd: 15887
        ),
    ]

    @Test("the named frames have these sizes", arguments: known)
    func sizesOfTheKnownFrames(_ known: Known) {
        #expect(SphericalExportMode.reframed(aspect: known.aspect).viewportTangentScale == known.tangentScale)
        for (resolution, size) in zip([ReframedResolution.hd1080, .qhd1440, .uhd2160], known.resolutions) {
            #expect(SphericalExportMode.reframed(aspect: known.aspect, resolution: resolution).exportRenderSize
                == RenderSize(width: size[0], height: size[1]))
        }
        for (limit, size) in zip([0, 3, 1081, 1280, 7680], known.limits) {
            #expect(SphericalExportMode.reframed(aspect: known.aspect).renderSize(longEdgeLimit: limit)
                == RenderSize(width: size[0], height: size[1]), "long edge \(limit)")
        }
    }

    @Test("the named frames take their resolutions from these widths of a sphere", arguments: known)
    func matchingOfTheKnownFrames(_ known: Known) {
        let expected: [(Int, ReframedResolution)] = [
            (-1, .uhd2160), (0, .uhd2160), (1, .hd1080), (known.qhd - 1, .hd1080), (known.qhd, .qhd1440),
            (known.uhd - 1, .qhd1440), (known.uhd, .uhd2160), (100_000, .uhd2160),
        ]
        for (width, resolution) in expected {
            #expect(SphericalExportMode.reframed(aspect: known.aspect).resolvingResolution(sphereWidth: width)
                == .reframed(aspect: known.aspect, resolution: resolution), "sphere \(width)")
        }
    }

    // MARK: - Reframe resolution

    @Test("a reframe's resolution sets its long edge; without one it is 4K")
    func resolutionLongEdge() {
        #expect(SphericalExportMode.reframed(aspect: .landscape16x9, resolution: .hd1080).exportRenderSize == RenderSize(width: 1920, height: 1080))
        #expect(SphericalExportMode.reframed(aspect: .landscape16x9, resolution: .qhd1440).exportRenderSize == RenderSize(width: 2560, height: 1440))
        #expect(SphericalExportMode.reframed(aspect: .portrait9x16, resolution: .hd1080).exportRenderSize == RenderSize(width: 1080, height: 1920))
        #expect(SphericalExportMode.reframed(aspect: .square, resolution: .uhd2160).exportRenderSize == RenderSize(width: 3840, height: 3840))
        #expect(SphericalExportMode.reframed(aspect: .square).exportRenderSize == RenderSize(width: 3840, height: 3840))
        #expect(SphericalExportMode.reframed(aspect: .portrait9x16, resolution: .hd1080).viewportTangentScale
            == SphericalExportMode.reframed(aspect: .portrait9x16).viewportTangentScale)
    }

    private func matching(aspect: ReframedAspect, sphereWidth: Int) -> ReframedResolution? {
        .matching(aspect: aspect, sphereWidth: sphereWidth, among: [.hd1080, .qhd1440, .uhd2160])
    }

    @Test("the matching resolution is the smallest that holds the sphere's pixels per degree at the default view")
    func matchingResolution() {
        // 8K sphere ≈ 1222 px/rad: 1080p's 960 is short, 1440p's 1280 holds it.
        #expect(matching(aspect: .landscape16x9, sphereWidth: 7680) == .qhd1440)
        // GoPro MAX 5376 (856) and a 5.7K sphere (917) fit 1080p (960).
        #expect(matching(aspect: .landscape16x9, sphereWidth: 5376) == .hd1080)
        #expect(matching(aspect: .landscape16x9, sphereWidth: 5760) == .hd1080)
        // A 9:16 frame keeps the preview's vertical extent over its long edge:
        // 1080 × 1920 already holds an 8K sphere's detail.
        #expect(matching(aspect: .portrait9x16, sphereWidth: 7680) == .hd1080)
        #expect(matching(aspect: .landscape16x9, sphereWidth: 16_000) == .uhd2160, "none holds it: the largest")
        #expect(matching(aspect: .landscape16x9, sphereWidth: 0) == .uhd2160, "unknown: 4K")
    }

    @Test("resolving fills only a reframe the user left to the source")
    func resolvingResolution() {
        #expect(SphericalExportMode.reframed(aspect: .landscape16x9).resolvingResolution(sphereWidth: 7680)
            == .reframed(aspect: .landscape16x9, resolution: .qhd1440))
        let chosen = SphericalExportMode.reframed(aspect: .landscape16x9, resolution: .uhd2160)
        #expect(chosen.resolvingResolution(sphereWidth: 5376) == chosen)
        let sphere = SphericalExportMode.equirectangular(size: EquirectangularSize(width: 5760))
        #expect(sphere.resolvingResolution(sphereWidth: 7680) == sphere)
        #expect(chosen.withoutResolution == .reframed(aspect: .landscape16x9))
        #expect(chosen.reframedAspect == .landscape16x9 && sphere.reframedAspect == nil)
    }

    @Test("a reframe without a resolution is stored without the field")
    func resolutionCompatibility() throws {
        let plain = try JSONEncoder().encode(SphericalExportMode.reframed(aspect: .square))
        #expect(String(decoding: plain, as: UTF8.self) == #"{"reframed":{"aspect":"square"}}"#)
        let chosen = SphericalExportMode.reframed(aspect: .square, resolution: .qhd1440)
        #expect(try JSONDecoder().decode(SphericalExportMode.self, from: JSONEncoder().encode(chosen)) == chosen)
        let older = Data(#"{"reframed":{"aspect":"portrait9x16"}}"#.utf8)
        #expect(try JSONDecoder().decode(SphericalExportMode.self, from: older) == .reframed(aspect: .portrait9x16))
    }
}
