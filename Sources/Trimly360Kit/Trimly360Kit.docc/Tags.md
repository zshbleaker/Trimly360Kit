# Writing tags

Put Spherical Video V2 boxes into a finished file, or keep a file's tags in a copy
that lost them.

## Overview

``SphericalVideoMetadataWriter`` works on box data in memory and writes no file.
Writing, keeping the old bytes until the write has succeeded, and naming the
software are yours.

A movie box can only grow when it follows all media data, because the chunk
offsets in it point into the data; a file made for streaming is refused
(`moovBeforeMediaData`). A track that already has `st3d` or `sv3d` is refused too.

```swift
/// A copy of a finished equirectangular MP4 with Spherical Video V2 tags. The
/// movie box has to follow all media data.
func writeTaggedCopy(of url: URL, to destination: URL) throws {
    let source = try LocalSphericalByteSource(url: url)
    let boxes = try SphericalVideoMetadataReader.topLevelBoxes(source)
    let movie = try SphericalVideoMetadataWriter.rewritableMoov(in: boxes, fileLength: source.length)
    guard let size = movie.size else { throw SphericalMetadataWriteError.malformed }
    let old = try source.read(at: movie.offset, count: Int(size))
    let tagged = try SphericalVideoMetadataWriter.injecting(
        intoMoovBox: old, bounds: .full, stereo: .mono, tool: "Example"
    )
    let end = movie.offset + size
    let tail = try source.read(at: end, count: Int(source.length - end))

    // The writing is yours. Writing into a copy, a failure loses nothing.
    try FileManager.default.copyItem(at: url, to: destination)
    let handle = try FileHandle(forWritingTo: destination)
    defer { try? handle.close() }
    try handle.seek(toOffset: UInt64(movie.offset))
    try handle.write(contentsOf: tagged + tail)
}
```

To carry the tags of an original into a transcoded copy, read them with
``SphericalVideoMetadataReader/readTags(_:)`` and use
``SphericalVideoMetadataWriter/restoring(_:toMoovBox:)``. The tags are copied as
they are and can hold private fields of the software that wrote them.
