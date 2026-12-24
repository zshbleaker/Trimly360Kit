//
//  SphericalPatternRecorder.swift
//  Trimly360KitTests
//
//  Writes what a host's tests compare rendered frames with: the lens pictures
//  of the synthetic camera, and what the CPU reference stitch makes of them
//  through a few views. A host keeps the files as fixed expected values, so
//  its tests depend neither on this package's maths nor on its test code.
//  Opt-in:
//
//      SPHERICAL_PATTERN_OUT=<directory> swift test --filter SphericalPatternRecorder
//

#if os(macOS)
import CoreGraphics
import CoreText
import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers
@testable import Trimly360Kit

@Suite("Spherical pattern recorder")
struct SphericalPatternRecorder {
    nonisolated private static let folder = ProcessInfo.processInfo.environment["SPHERICAL_PATTERN_OUT"]
        .map { URL(fileURLWithPath: $0, isDirectory: true) }

    private static func write(_ rgba: [UInt8], width: Int, height: Int, _ name: String) throws {
        let folder = try #require(folder)
        let provider = try #require(CGDataProvider(data: Data(rgba) as CFData))
        let image = try #require(CGImage(
            width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: width * 4,
            space: CGColorSpace(name: CGColorSpace.sRGB)!,
            bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue),
            provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent
        ))
        let url = folder.appendingPathComponent("spherical-pattern-\(name).png")
        let destination = try #require(CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(destination, image, nil)
        #expect(CGImageDestinationFinalize(destination))
    }

    /// `view-150_-20_75`: yaw, pitch and field of view, to two decimals.
    private static func name(_ view: SphericalView) -> String {
        let numbers = [view.yawDegrees, view.pitchDegrees, view.fovDegrees].map { value in
            String(format: "%g", (value * 100).rounded() / 100 + 0)
        }
        return "view-" + numbers.joined(separator: "_")
    }

    @Test("the lens pictures and the stitched views", .enabled(if: folder != nil))
    func record() async throws {
        let folder = try #require(Self.folder)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let (calibration, textures) = try await PatternFrames.leveledX3LensPair()
        let layout = SphericalLayout.dualFisheye(.twoTracks(lens0: 1, lens1: 2), calibration)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        try encoder.encode(layout).write(to: folder.appendingPathComponent("spherical-pattern-layout.json"))
        for (index, texture) in textures.enumerated() {
            try Self.write(texture.rgba, width: texture.width, height: texture.height, "lens\(index)")
        }
        for (index, texture) in Self.wordTextures(calibration).enumerated() {
            try Self.write(texture.rgba, width: texture.width, height: texture.height, "stop-lens\(index)")
        }

        func stitch(_ directions: SphericalDirections, _ width: Int, _ height: Int, _ name: String) throws {
            let rgba = ReferenceStitcher.stitch(textures, layout: layout, width: width, height: height, directions: directions)
            try Self.write(rgba, width: width, height: height, "\(name)-\(width)x\(height)")
        }
        let path = try #require(SphericalViewPath(keys: [
            .init(time: 2.0 / 30, view: SphericalView(yawDegrees: -120, pitchDegrees: -30, fovDegrees: 110), easesToNext: true),
            .init(time: 10.0 / 30, view: SphericalView(yawDegrees: 100, pitchDegrees: 35, fovDegrees: 70), easesToNext: false),
        ]))
        let views = [
            SphericalView(yawDegrees: 150, pitchDegrees: -20, fovDegrees: 75),
            SphericalView(yawDegrees: -70, pitchDegrees: 25, fovDegrees: 100),
            SphericalView(yawDegrees: -80, pitchDegrees: 25, fovDegrees: 100),
            SphericalView(yawDegrees: 30, pitchDegrees: 10, fovDegrees: 90),
            SphericalView.front,
        ] + [2.0, 3, 6, 9].map { path.view(at: $0 / 30) }
        for view in views { try stitch(.viewport(view), 192, 108, Self.name(view)) }
        // An analysis direction is square; a 9:16 export is the middle of the 16:9 frame.
        try stitch(.viewport(SphericalView.analysisDirections[1]), 108, 108, Self.name(SphericalView.analysisDirections[1]))
        let portrait = SphericalExportMode.reframed(aspect: .portrait9x16).viewportTangentScale
        try stitch(.viewport(views[0], halfWidthScale: portrait), 108, 192, Self.name(views[0]))
        try stitch(.equirectangular, 256, 128, "sphere")
    }

    // MARK: - A word behind the camera

    /// The lens pictures of a sphere that is white but for "STOP" at yaw 180.
    private static func wordTextures(_ calibration: LensCalibration) -> [RGBATexture] {
        let side = 1024
        let (width, height) = (4096, 2048)
        var canvas = [UInt8](repeating: 255, count: width * height)
        canvas.withUnsafeMutableBytes { buffer in
            guard let context = CGContext(
                data: buffer.baseAddress, width: width, height: height, bitsPerComponent: 8,
                bytesPerRow: width, space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue
            ) else { return }
            // Cap height ~ 21° of latitude, the word ~ 64° of longitude.
            let font = CTFontCreateWithName("Helvetica-Bold" as CFString, 330, nil)
            let line = CTLineCreateWithAttributedString(NSAttributedString(string: "STOP", attributes: [
                NSAttributedString.Key(kCTFontAttributeName as String): font,
                NSAttributedString.Key(kCTForegroundColorFromContextAttributeName as String): true,
            ]))
            let bounds = CTLineGetBoundsWithOptions(line, [])
            context.setFillColor(gray: 0, alpha: 1)
            context.textPosition = CGPoint(x: CGFloat(width) / 2 - bounds.midX, y: CGFloat(height) / 2 - bounds.midY)
            CTLineDraw(line, context)
        }
        /// The grey level at longitude `lon` from the canvas centre, latitude `lat`; nearest sample.
        func level(lon: Double, lat: Double) -> UInt8 {
            var relative = lon
            while relative > .pi { relative -= 2 * .pi }
            while relative < -.pi { relative += 2 * .pi }
            let x = min(max(Int((relative / (2 * .pi) + 0.5) * Double(width)), 0), width - 1)
            // Row 0 of the bitmap is the top, so a larger latitude is a smaller row.
            let y = min(max(Int((0.5 - lat / .pi) * Double(height)), 0), height - 1)
            return canvas[y * width + x]
        }
        return (0..<2).map { index in
            var rgba = [UInt8](repeating: 0, count: side * side * 4)
            let rect = calibration.frameRect(ofLens: index)!
            let lens = calibration.lenses[index]
            let lensToView = LensProjection.viewToLens(calibration)[index].transposed
            for y in 0..<side {
                for x in 0..<side {
                    let u = rect.x + (Double(x) + 0.5) * rect.width / Double(side)
                    let v = rect.y + (Double(y) + 0.5) * rect.height / Double(side)
                    let at = (y * side + x) * 4
                    rgba[at + 3] = 255
                    guard let d = PatternFrames.meiUnproject(lens, u, v),
                          SphericalMath.offAxisDegrees(d) < calibration.maxTheta else { continue }
                    let (lon, lat) = SphericalMath.lonLat(of: lensToView.apply(d))
                    let grey = level(lon: lon - .pi, lat: lat)
                    rgba[at] = grey; rgba[at + 1] = grey; rgba[at + 2] = grey
                }
            }
            return RGBATexture(rgba: rgba, width: side, height: side)
        }
    }
}
#endif
