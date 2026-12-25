/// Why metadata cannot be written into a file.
public nonisolated enum MP4WriteError: Error, Equatable, Sendable {
    /// The file has no movie box.
    case noMoov
    /// Media data follows the movie box, so that a larger movie box would move
    /// it away from its chunk offsets.
    case moovBeforeMediaData
    /// The video track already has a V2 box, `st3d` or `sv3d`.
    case alreadyTagged
    /// The movie box has no video track of a known codec.
    case noVisualSampleEntry
    /// A box is damaged, or its size does not fit the file.
    case malformed
}
