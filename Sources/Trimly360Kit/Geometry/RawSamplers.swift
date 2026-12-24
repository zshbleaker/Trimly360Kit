//
//  RawSamplers.swift
//  Trimly360Kit
//
//  One way to read the raw video of every 360° camera: for a direction of
//  the sphere, which input textures to read, where, and with what weight.
//  The fisheye pairs (Insta360 side-by-side frames, Insta360 and DJI
//  two-track files), the GoPro EAC tracks and a stitched equirectangular
//  input answer the same question. `SphericalSampler` answers it by video
//  track for a whole layout; these are what it wraps. Ported from
//  raw360-formats `lib/src/raw_sampler.dart` (MIT, see THIRD_PARTY_NOTICES.md).
//
//  One direction at a time: a reference to check a renderer against, far too
//  slow to render a frame of video with.
//

import Foundation

/// One read of an input texture: which texture, where (continuous pixels of
/// its declared size, top-left origin, pixel centres at half pixels), and the
/// share of the output pixel (the shares of a pixel add up to 1).
nonisolated struct RawSample: Hashable, Sendable {
    var texture: Int
    var x: Double
    var y: Double
    var weight: Double
}

/// The size of an input texture, in pixels.
nonisolated struct TextureSize: Hashable, Sendable {
    var width: Int
    var height: Int
}

/// What the input textures of a raw video give to each direction of the sphere.
nonisolated protocol RawSampler: Sendable {
    /// Sizes of the input textures, in the order the sampler numbers them.
    var textureSizes: [TextureSize] { get }
    /// What the textures give to a view direction (unit or not); empty when
    /// nothing sees it.
    func samples(for direction: Vec3) -> [RawSample]
}

/// The fisheye pair of a calibration read from regions of textures: lens i is
/// read less than `maxTheta` off its axis, only where it lands inside the
/// frame rect of its area on the canvas (`LensCalibration.canvasFrame(ofLens:)`),
/// which maps onto its whole region; the two lenses blend between
/// `blendStart` and `blendEnd`.
nonisolated struct FisheyePairSampler: RawSampler {
    let calibration: LensCalibration
    /// The region of each lens, lens 0 first.
    let regions: [LensRegion]
    let textureSizes: [TextureSize]
    private let viewToLens: [Mat3]
    private let frameRects: [CanvasRect]

    init(calibration: LensCalibration, regions: [LensRegion], textureSizes: [TextureSize]) {
        self.calibration = calibration
        self.regions = regions
        self.textureSizes = textureSizes
        viewToLens = LensProjection.viewToLens(calibration)
        frameRects = calibration.lenses.indices.map(calibration.canvasFrame(ofLens:))
    }

    /// The regions of a side-by-side frame: lens 0 in the left half, lens 1
    /// in the right half of texture 0.
    static func sideBySideRegions() -> [LensRegion] {
        [LensRegion(texture: 0, x: 0, y: 0, width: 0.5, height: 1), LensRegion(texture: 0, x: 0.5, y: 0, width: 0.5, height: 1)]
    }

    /// Whole textures: lens i fills texture `textureOfLens[i]`.
    static func wholeTextureRegions(_ textureOfLens: [Int]) -> [LensRegion] {
        textureOfLens.map { LensRegion(texture: $0, x: 0, y: 0, width: 1, height: 1) }
    }

    /// A sampler of one side-by-side frame of `frameWidth` × `frameHeight`.
    static func sideBySide(calibration: LensCalibration, frameWidth: Int, frameHeight: Int) -> FisheyePairSampler {
        FisheyePairSampler(calibration: calibration, regions: sideBySideRegions(), textureSizes: [TextureSize(width: frameWidth, height: frameHeight)])
    }

    func samples(for direction: Vec3) -> [RawSample] {
        lensSamples(for: direction).map(\.sample)
    }

    /// What each lens gives to a direction, with the lens of each read: the
    /// weights are made to add up to 1 (`LensBlend.resolve`); empty when no
    /// lens sees the direction.
    func lensSamples(for direction: Vec3) -> [(lens: Int, sample: RawSample)] {
        var found: [(lens: Int, sample: RawSample, theta: Double)] = []
        let count = min(viewToLens.count, regions.count, calibration.lenses.count)
        for i in 0..<count {
            let d = viewToLens[i].apply(direction)
            guard let canvas = LensProjection.project(calibration.model, calibration.lenses[i], d, maxTheta: calibration.maxTheta) else { continue }
            // Lens-local fractions of the part of its area the frame shows
            let rect = frameRects[i]
            let lx = (canvas.x - rect.x) / rect.width
            let ly = (canvas.y - rect.y) / rect.height
            guard lx >= 0, lx < 1, ly >= 0, ly < 1 else { continue }
            let region = regions[i]
            guard region.texture >= 0, region.texture < textureSizes.count else { continue }
            let size = textureSizes[region.texture]
            let left = region.x * Double(size.width)
            let right = (region.x + region.width) * Double(size.width)
            let top = region.y * Double(size.height)
            let bottom = (region.y + region.height) * Double(size.height)
            // Kept half a pixel inside the region, so that bilinear sampling never reads the other lens of a
            // side-by-side frame
            let x = Self.within(left + lx * (right - left), left + 0.5, right - 0.5)
            let y = Self.within(top + ly * (bottom - top), top + 0.5, bottom - 0.5)
            let theta = SphericalMath.offAxisDegrees(d)
            let weight = LensBlend.weight(thetaDegrees: theta, start: calibration.blendStart, end: calibration.blendEnd)
            found.append((lens: i, sample: RawSample(texture: region.texture, x: x, y: y, weight: weight), theta: theta))
        }
        let shares = LensBlend.resolve(found.map { (index: $0.lens, theta: $0.theta, weight: $0.sample.weight) })
        return shares.map { share in
            let entry = found.first { $0.lens == share.index }!
            var sample = entry.sample
            sample.weight = share.weight
            return (lens: entry.lens, sample: sample)
        }
    }

    /// `value` clamped to [low, high], the middle of the two when the range is
    /// empty (a region under a pixel wide).
    private static func within(_ value: Double, _ low: Double, _ high: Double) -> Double {
        low > high ? (low + high) / 2 : min(max(value, low), high)
    }
}

/// The two EAC tracks of a GoPro .360, turned from the view frame into the
/// camera frame of the face table by `viewToCamera`: the geometry's own by
/// default (levelled by its start gravity, `GoProEACGeometry.viewToCamera`).
nonisolated struct GoProEACSampler: RawSampler {
    let geometry: GoProEACGeometry
    let viewToCamera: Mat3

    init(geometry: GoProEACGeometry, viewToCamera: Mat3? = nil) {
        self.geometry = geometry
        self.viewToCamera = viewToCamera ?? geometry.viewToCamera
    }

    var textureSizes: [TextureSize] {
        [TextureSize(width: geometry.trackWidth, height: geometry.trackHeight), TextureSize(width: geometry.trackWidth, height: geometry.trackHeight)]
    }

    func samples(for direction: Vec3) -> [RawSample] {
        geometry.samples(viewToCamera: viewToCamera, direction: direction)
    }
}

/// A stitched equirectangular input (texture 0), cropped by its bounds: the
/// texture covers the longitudes and latitudes the bounds leave, and
/// directions outside the crop see nothing.
nonisolated struct EquirectangularSampler: RawSampler {
    let bounds: EquirectBounds
    let textureSize: TextureSize

    init(bounds: EquirectBounds, textureSize: TextureSize) {
        self.bounds = bounds
        self.textureSize = textureSize
    }

    var textureSizes: [TextureSize] { [textureSize] }

    func samples(for direction: Vec3) -> [RawSample] {
        let (lon, lat) = SphericalMath.lonLat(of: direction)
        // Fractions of the full sphere, longitude from the left, latitude from the top
        let u = (lon / .pi + 1) / 2
        let v = 0.5 - lat / .pi
        let width = 1 - bounds.left - bounds.right
        let height = 1 - bounds.top - bounds.bottom
        guard width > 0, height > 0 else { return [] }
        let lu = (u - bounds.left) / width
        let lv = (v - bounds.top) / height
        // The whole circle is closed: longitude +180° is the one the right edge
        // belongs to, and it is the same direction as −180° on the left edge.
        let wraps = bounds.left == 0 && bounds.right == 0
        guard lu >= 0, wraps ? lu <= 1 : lu < 1, lv >= 0, lv < 1 else { return [] }
        let w = Double(textureSize.width), h = Double(textureSize.height)
        let y = min(max(lv * h, 0.5), h - 0.5)
        let x = lu * w
        // Half a pixel at each end of a full circle lies between the last
        // column and the first, which are neighbours — blend them, as a
        // wrapping bilinear read would, instead of clamping to one of them.
        // Two reads at the column centres keep it to plain bilinear reads.
        // A crop's edge is an edge: clamped.
        if wraps, x < 0.5 || x > w - 0.5 {
            let towardFirst = x < 0.5 ? x + 0.5 : x - (w - 0.5)
            return [
                RawSample(texture: 0, x: 0.5, y: y, weight: towardFirst),
                RawSample(texture: 0, x: w - 0.5, y: y, weight: 1 - towardFirst),
            ]
        }
        return [RawSample(texture: 0, x: min(max(x, 0.5), w - 0.5), y: y, weight: 1)]
    }
}
