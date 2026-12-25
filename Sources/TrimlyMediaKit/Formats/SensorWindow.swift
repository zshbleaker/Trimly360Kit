/// The window of the sensor the frames of a video show (field 27 of an
/// Insta360 trailer), in canvas pixels: a window of `width` × `height` cut
/// from the area of `sourceWidth` × `sourceHeight` each lens owns on the
/// canvas, centred in it and moved by the offsets. "5952 5952 5984 5984" on
/// an X3 photo, "5376 5376 5312 5312" on an X5 video (measured: the seam is
/// sharpest there, not on the whole square).
public nonisolated struct SensorWindow: Codable, Hashable, Sendable {
    /// The width of the area the window is cut from.
    public internal(set) var sourceWidth: Int
    /// The height of the area the window is cut from.
    public internal(set) var sourceHeight: Int
    /// The width of the window.
    public internal(set) var width: Int
    /// The height of the window.
    public internal(set) var height: Int
    /// How far the window is moved right from the middle of the area.
    public internal(set) var offsetX: Int
    /// How far the window is moved down from the middle of the area.
    public internal(set) var offsetY: Int

    public init(sourceWidth: Int, sourceHeight: Int, width: Int, height: Int, offsetX: Int = 0, offsetY: Int = 0) {
        self.sourceWidth = sourceWidth; self.sourceHeight = sourceHeight
        self.width = width; self.height = height
        self.offsetX = offsetX; self.offsetY = offsetY
    }

    /// Whether the window can place a frame: positive sizes.
    public var isUsable: Bool { sourceWidth > 0 && sourceHeight > 0 && width > 0 && height > 0 }
}
