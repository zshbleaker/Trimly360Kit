//
//  ReframedFrame.swift
//  Trimly360Kit
//
//  The frame of a reframed export: its shape and its resolution. Both are open
//  values, so that a caller offers the ones it wants. Their text is what files
//  store: the names of the three known ones of each stay as they are, any other
//  says its numbers. Text from a file is checked against the same bounds as a
//  caller's numbers.
//

import Foundation

/// The shape of the frame of a reframed export: its width to its height, in
/// whole numbers.
///
/// The two numbers are reduced, so 8:10 is the same value as 4:5. A shape lies
/// between 1:4 and 4:1, and neither of its reduced numbers is above 10 000, which
/// the size of any picture up to 8K fits.
///
/// A frame keeps the vertical extent that the view has in 16:9, at the same zoom.
/// A narrower frame shows the centre of that picture. A wider one shows more to
/// both sides than the field of view of the view says, and stretches what is
/// near its edges more (``viewportTangentScale``). At every shape within the
/// bounds the edges stay less than a full turn apart and nothing is shown twice.
///
/// The encoded form is stable: ``rawValue``.
public nonisolated struct ReframedAspect: RawRepresentable, Codable, Hashable, Sendable {
    /// The width of the shape, reduced.
    public let width: Int
    /// The height of the shape, reduced.
    public let height: Int

    /// The shape `width` to `height`, reduced. Nil when a number is not
    /// positive, or the shape is outside of the bounds: a shape is never changed
    /// into another one.
    public init?(width: Int, height: Int) {
        guard width > 0, height > 0 else { return nil }
        var (divisor, rest) = (width, height)
        while rest != 0 { (divisor, rest) = (rest, divisor % rest) }
        let (width, height) = (width / divisor, height / divisor)
        // The numbers are bounded before anything is multiplied.
        guard width <= Self.largestTerm, height <= Self.largestTerm,
              width <= height * Self.widestRatio, height <= width * Self.widestRatio
        else { return nil }
        self.init(reducedWidth: width, height: height)
    }

    private init(reducedWidth: Int, height: Int) {
        self.width = reducedWidth
        self.height = height
    }

    private static let widestRatio = 4
    private static let largestTerm = 10_000

    /// 16:9.
    public static let landscape16x9 = ReframedAspect(reducedWidth: 16, height: 9)
    /// 9:16.
    public static let portrait9x16 = ReframedAspect(reducedWidth: 9, height: 16)
    /// 1:1.
    public static let square = ReframedAspect(reducedWidth: 1, height: 1)

    /// Reads ``rawValue``. A shape in numbers need not be reduced, and `16x9`
    /// is ``landscape16x9``. Nil for any other text, and outside of the bounds.
    public init?(rawValue: String) {
        switch rawValue {
        case "landscape16x9": self = .landscape16x9
        case "portrait9x16": self = .portrait9x16
        case "square": self = .square
        default:
            let numbers = rawValue.split(separator: "x", omittingEmptySubsequences: false)
            guard numbers.count == 2, let width = wholeNumber(numbers[0]), let height = wholeNumber(numbers[1])
            else { return nil }
            self.init(width: width, height: height)
        }
    }

    /// The text of the shape, as it is stored: `landscape16x9`, `portrait9x16`
    /// or `square` for those three, else the width and the height, as in `4x5`.
    public var rawValue: String {
        // By the numbers: comparing shapes may go through this text.
        switch (width, height) {
        case (16, 9): "landscape16x9"
        case (9, 16): "portrait9x16"
        case (1, 1): "square"
        default: "\(width)x\(height)"
        }
    }

    /// Width over height.
    var ratio: Double { Double(width) / Double(height) }

    /// The width of the frame's image plane against that of a 16:9 frame of the
    /// same height: 1 for 16:9, less for a narrower frame, more for a wider one.
    public var viewportTangentScale: Double { ratio / Self.landscape16x9.ratio }
}

/// The resolution of a reframed export, by the long edge of its frame.
///
/// The long edge is an even number of pixels from 64 to 8192. The device that
/// writes may still refuse a size: a square of 8192 has twice the pixels of 8K.
///
/// A sphere holds fewer pixels per degree than one may think: ≈ 21 on an 8K one
/// and ≈ 15 on a GoPro MAX's, while a 4K frame of the default 90° view has ≈ 33.
/// ``SphericalExportMode/resolvingResolution(sphereWidth:among:)`` picks the one
/// that suits a source.
///
/// The encoded form is stable: ``rawValue``.
public nonisolated struct ReframedResolution: RawRepresentable, Codable, Hashable, Sendable {
    /// The long edge a reframe at this resolution composes at, in pixels.
    public let longEdge: Int

    /// A long edge in pixels. Nil when it is odd or outside of 64 … 8192: a size
    /// is never changed into another one.
    public init?(longEdge: Int) {
        guard Self.longEdges.contains(longEdge), longEdge.isMultiple(of: 2) else { return nil }
        self.init(checked: longEdge)
    }

    private init(checked longEdge: Int) {
        self.longEdge = longEdge
    }

    private static let longEdges = 64...8192

    /// A long edge of 1920 pixels.
    public static let hd1080 = ReframedResolution(checked: 1920)
    /// A long edge of 2560 pixels.
    public static let qhd1440 = ReframedResolution(checked: 2560)
    /// A long edge of 3840 pixels.
    public static let uhd2160 = ReframedResolution(checked: 3840)

    /// Reads ``rawValue``. `1920` is ``hd1080``. Nil for any other text, and
    /// outside of the bounds.
    public init?(rawValue: String) {
        switch rawValue {
        case "hd1080": self = .hd1080
        case "qhd1440": self = .qhd1440
        case "uhd2160": self = .uhd2160
        default:
            guard let longEdge = wholeNumber(rawValue[...]) else { return nil }
            self.init(longEdge: longEdge)
        }
    }

    /// The text of the resolution, as it is stored: `hd1080`, `qhd1440` or
    /// `uhd2160` for those three, else the long edge in pixels, as in `1350`.
    public var rawValue: String {
        switch longEdge {
        case 1920: "hd1080"
        case 2560: "qhd1440"
        case 3840: "uhd2160"
        default: String(longEdge)
        }
    }

    /// The smallest of `choices` whose frame of the default view (90°, at the
    /// centre) holds at least about as many pixels per degree as a sphere
    /// `sphereWidth` pixels around; the largest when none does, and when the
    /// sphere is unknown. Nil only when there are no choices.
    static func matching(aspect: ReframedAspect, sphereWidth: Int, among choices: [ReframedResolution]) -> ReframedResolution? {
        let ascending = choices.sorted { $0.longEdge < $1.longEdge }
        guard sphereWidth > 0 else { return ascending.last }
        let source = Double(sphereWidth) / (2 * .pi)
        let mode = SphericalExportMode.reframed(aspect: aspect)
        let projection = SphericalOutputProjection.viewport(.front, halfWidthScale: mode.viewportTangentScale)
        return ascending.first { resolution in
            let size = mode.renderSize(longEdgeLimit: resolution.longEdge)
            return SphericalSupersampling.outputPixelsPerRadian(projection, width: size.width) >= source * matchingSlack
        } ?? ascending.last
    }

    /// 10 % short of the source still counts as matching it: 1440p against
    /// an 8K sphere is 1280 against 1222 px/rad, a 5.7K one 1080p's 960 against 917.
    private static let matchingSlack = 0.9
}

/// A positive whole number written in digits alone, without a sign or a leading
/// zero; nil for any other text, and for one too large for an `Int`.
private nonisolated func wholeNumber(_ text: Substring) -> Int? {
    let digits = UInt8(ascii: "0")...UInt8(ascii: "9")
    guard text.utf8.first != UInt8(ascii: "0"), text.utf8.allSatisfy(digits.contains) else { return nil }
    return Int(text)
}
