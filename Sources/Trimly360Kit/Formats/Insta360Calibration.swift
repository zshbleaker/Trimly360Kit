//
//  Insta360Calibration.swift
//  Trimly360Kit
//
//  The calibration strings of the Insta360 trailer: numbers joined by
//  underscores, the first one the number of lenses (2), the last one a packed
//  word whose high 16 bits name the version. Pixel values are in a
//  calibration canvas of one area per lens side by side (11904 × 5952 on the
//  X3, 16000 × 6000 on the X4, 10752 × 5376 on the X5). Every string lists
//  lens 0 first. Ported from raw360-formats `lib/src/insta360_trailer.dart`
//  (`calibrationOf`, `parseInsta360OffsetV1/V3/V6`) and the nominal X3 of
//  `dual_fisheye_math.dart` (MIT, see THIRD_PARTY_NOTICES.md).
//
//  | String | Tokens per lens | Model |
//  | V1 (16 tokens) | radius cx cy yaw pitch roll; then canvas width, height, packed word | equidistant |
//  | V3 (40 tokens) | xi fx fy cx cy yaw pitch roll tx ty tz k1 k2 k3 p1 p2 w h type | Mei, 3 radial, 2 tangential |
//  | V6 (56 tokens) | … k1 k2 k3 k4 k5 p1 p2 p3 p4 s1 s2 s3 s4 w h type | Mei, 5 radial; p3, p4, s1–s4 unread |
//
//  The results stay in canvas pixels, window nil: `SphericalProbe` applies
//  the sensor window of a video (field 27) on top.
//

@_spi(Trimly360Kit) import TrimlyMediaKit
import Foundation

nonisolated enum Insta360Calibration {
    /// Tokens per lens of a V3 string: xi fx fy cx cy yaw pitch roll tx ty tz
    /// k1 k2 k3 p1 p2 w h type. The lens count comes first and a packed word
    /// last (packed >> 16 = 3): 40 tokens for two lenses.
    private static let v3LensTokens = 19
    /// Tokens per lens of a V6 string: … k1 k2 k3 k4 k5 p1 p2 p3 p4 s1 s2 s3
    /// s4 w h type, 56 tokens for two lenses (packed >> 16 = 6). The Mei model
    /// takes the five radial terms; p3, p4 and the thin prism terms stay
    /// unread: GyroView (ADR 0032) measured that every reading of them makes
    /// the V6 of an X5 agree less with its V3.
    private static let v6LensTokens = 27
    /// Tokens per lens of a V1 string: radius cx cy yaw pitch roll; then the
    /// canvas width and height and a packed word, 16 tokens for two lenses.
    private static let v1LensTokens = 6

    /// The calibration of the file whose trailer is `trailer`: the Mei model
    /// of its V3 string (validated against Insta360 Studio on the X3), else of
    /// its V6 string (the only string of the X6), else the equidistant model
    /// of its V1 string; nil when it has none of them. Gravity comes from the
    /// mean accelerometer of the trailer, else from `accelerometer`, else the
    /// camera is taken as upright.
    static func calibration(of trailer: Insta360Trailer, accelerometer: Vec3? = nil) -> LensCalibration? {
        let parsed = trailer.offsetV3.flatMap(parseV3) ?? trailer.offsetV6.flatMap(parseV6) ?? trailer.offsetV1.flatMap(parseV1)
        guard var calibration = parsed else { return nil }
        let gravity = trailer.meanAccelerometer ?? accelerometer
        calibration.downBody = Leveling.downBodyFromAccelerometer(gravity)
        calibration.gravity = gravity == nil ? .none : .imu
        calibration.serial = trailer.serial
        calibration.cameraModel = trailer.cameraModel
        calibration.source = .file
        return calibration
    }

    /// The Mei model of the V3 calibration string of a two-lens camera, in
    /// canvas pixels and degrees; nil when it is not one, its packed word included.
    static func parseV3(_ offset: String) -> LensCalibration? {
        guard let tokens = numbers(offset), tokens.count == 2 + 2 * v3LensTokens, tokens[0] == 2, packedVersion(tokens, 3) else { return nil }
        let canvasWidth = tokens[1 + 16], canvasHeight = tokens[1 + 17]
        guard canvasHeight > 0, canvasWidth > 0 else { return nil }
        func lens(_ index: Int) -> Lens {
            let t = Array(tokens[(1 + index * v3LensTokens)..<(1 + (index + 1) * v3LensTokens)])
            // t[8] to t[10]: the offset of the lens from the centre of the camera, in metres, which the stitch neglects
            return Lens(cx: t[3], cy: t[4], yaw: t[5], pitch: t[6], roll: t[7], xi: t[0], fx: t[1], fy: t[2],
                        k1: t[11], k2: t[12], k3: t[13], p1: t[14], p2: t[15])
        }
        return LensCalibration(model: .mei, lenses: [lens(0), lens(1)], areaWidth: canvasWidth / 2, areaHeight: canvasHeight)
    }

    /// The Mei model of the V6 calibration string, with its five radial terms
    /// (p3, p4 and the thin prism terms are left out); nil when it is not one.
    static func parseV6(_ offset: String) -> LensCalibration? {
        guard let tokens = numbers(offset), tokens.count == 2 + 2 * v6LensTokens, tokens[0] == 2, packedVersion(tokens, 6) else { return nil }
        let canvasWidth = tokens[1 + 24], canvasHeight = tokens[1 + 25]
        guard canvasHeight > 0, canvasWidth > 0 else { return nil }
        func lens(_ index: Int) -> Lens {
            let t = Array(tokens[(1 + index * v6LensTokens)..<(1 + (index + 1) * v6LensTokens)])
            return Lens(cx: t[3], cy: t[4], yaw: t[5], pitch: t[6], roll: t[7], xi: t[0], fx: t[1], fy: t[2],
                        k1: t[11], k2: t[12], k3: t[13], k4: t[14], k5: t[15], p1: t[16], p2: t[17])
        }
        return LensCalibration(model: .mei, lenses: [lens(0), lens(1)], areaWidth: canvasWidth / 2, areaHeight: canvasHeight)
    }

    /// The equidistant model of the V1 calibration string; nil when it is not
    /// one. The order of the lens tokens is radius, cx, cy (the files
    /// contradict the README of gitbellcreek/Insta360, which puts the radius last).
    static func parseV1(_ offset: String) -> LensCalibration? {
        guard let tokens = numbers(offset), tokens.count == 4 + 2 * v1LensTokens, tokens[0] == 2 else { return nil }
        let canvasWidth = tokens[1 + 2 * v1LensTokens], canvasHeight = tokens[1 + 2 * v1LensTokens + 1]
        guard canvasHeight > 0, canvasWidth > 0 else { return nil }
        func lens(_ index: Int) -> Lens {
            let t = Array(tokens[(1 + index * v1LensTokens)..<(1 + (index + 1) * v1LensTokens)])
            return Lens(cx: t[1], cy: t[2], yaw: t[3], pitch: t[4], roll: t[5], radius: t[0])
        }
        return LensCalibration(model: .equidistant, lenses: [lens(0), lens(1)], areaWidth: canvasWidth / 2, areaHeight: canvasHeight)
    }

    /// Nominal values of an Insta360 X3, for a frame whose squares have
    /// `frameSquare` pixels a side: what a file without a calibration of its
    /// own is drawn with. Mean values of real X3 units scaled to the square
    /// (focal 0.777 of the side), both lenses centred in their square,
    /// sensors sideways (roll 90), camera upright. The seams may be off by a
    /// few pixels.
    static func nominalX3(frameSquare: Int) -> LensCalibration {
        let side = Double(frameSquare)
        func lens(_ index: Int) -> Lens {
            Lens(cx: side / 2 + Double(index) * side, cy: side / 2, yaw: 0, pitch: 0, roll: 90,
                 xi: 1.948, fx: 0.777 * side, fy: 0.777 * side, k1: 0.39, k2: 1.28, k3: -3.94)
        }
        return LensCalibration(model: .mei, lenses: [lens(0), lens(1)], canvasSquare: side, source: .nominal)
    }

    /// Whether the packed word that ends the string names `version` in its
    /// high 16 bits: a string of the right length whose word names another
    /// version is another layout, read wrongly token by token.
    private static func packedVersion(_ tokens: [Double], _ version: Int) -> Bool {
        guard let packed = tokens.last, packed == packed.rounded(), packed >= 0, packed < Double(Int.max) else { return false }
        return Int(packed) >> 16 == version
    }

    /// The underscore-separated numbers of `text`, nil when one is not a finite number.
    private static func numbers(_ text: String) -> [Double]? {
        var numbers: [Double] = []
        for token in text.trimmingCharacters(in: .whitespacesAndNewlines).split(separator: "_", omittingEmptySubsequences: false) {
            guard let value = Double(token), value.isFinite else { return nil }
            numbers.append(value)
        }
        return numbers
    }
}
