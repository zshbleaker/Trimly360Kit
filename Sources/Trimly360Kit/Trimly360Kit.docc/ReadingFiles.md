# Reading files

What the library decides about a file, what it reads for it, and what can go
wrong.

## Overview

| You have | Call | Who does the reading |
|---|---|---|
| a local file URL | ``SphericalVideo/open(_:keepingAsset:)`` | the library; you hold security-scoped access |
| an `AVAsset` and its bytes | ``SphericalAssetProbe/request(for:pathExtension:)``, then ``SphericalProbeRequest/inspect(reading:cameras:)`` | you |
| tracks from your demuxer and bytes from anywhere | a ``SphericalProbeRequest`` of your own, then `inspect` | you |
| container bytes and only the standard tags wanted | ``SphericalVideoMetadataReader/read(_:)`` | you |

The answer is a ``SphericalInspection``: the request it was made on, the
metadata it read, and the outcome.

- `supported`: there is a layout. Nothing was decoded, and the calibration may be
  nominal.
- `unsupported`: a 360° video, or one that claims to be, that cannot be shown.
  The reason says which.
- `noEvidence`: nothing says that it is 360°. It does not mean that the file is
  flat: damaged boxes look the same as missing ones.
- `notProbed`: the file was not looked at, for its extension or for having no
  video track.

A failed read is an error, never an outcome, so do not store it as one.

To go on and draw the video, open it with `keepingAsset: true`. A ``SphericalVideo``
with a layout then has the ``SphericalVideo/asset`` it was probed through, for
``SphericalComposition`` and ``SphericalStillComposition``, and the file stays open as
long as the value or the asset is in use. Without it `asset` is nil, and only a
recording that can have telemetry stays open.

## Which declaration wins

1. For `insv`, `osv` and `360`, the camera's own rules, from the tracks and the
   camera's data in the file. What the format description declares is ignored.
2. For any other file, the projection the first video track's format description
   declares (equirectangular or half). Then no boxes are read. A declared
   frame packing makes it stereo, which is not rendered.
3. Else the Spherical Video boxes: V2 first, field by field, V1 where V2 says
   nothing. Stereo other than mono, then cube map, mesh and an unusable crop are
   refused.

A file that only says it is stereo is no evidence of a sphere, and neither is a
picture that is twice as wide as high.

For an Insta360, the calibration comes from the file's V3 string, else V6, else
V1, else from the store you pass, else from typical values of the X3.

## What is read

Every read goes through the byte source. AVFoundation's loading of tracks comes
on top where the library makes the request from an asset.

| Call | Reads at most about |
|---|---|
| `inspect`, `.insv` | the last 64 KiB; then the metadata record (1 MiB) and the start of the motion record (1 MiB) when they are not in it |
| `inspect`, `.osv` | box headers, 256 KiB of the `camd` box, the heads of the telemetry tables and a few small samples |
| `inspect`, `.360` | the heads of the telemetry tables and the first telemetry packet (up to four, 1 MiB each) |
| `inspect`, other files | nothing when the format description declares a sphere; else box headers, the video track's handler and sample description (1 MiB) and its `uuid` boxes |
| ``SphericalMotionReader/read(_:layout:)`` | the whole telemetry: Insta360 up to 256 MiB, Osmo 360 up to 96 MiB, GoPro up to 64 MiB, plus sample tables (32 MiB) |
| ``SphericalMotionReader/mayHaveMotion(_:)`` | nothing |

Past a limit the telemetry says that it ends early
(``SphericalMotionTrack/isTruncated``). For an Osmo 360 recording past its limit
every n-th frame is read instead.

## The byte source

A ``SphericalByteSource`` has a `length` and a blocking `read(at:count:)`.

- Offsets are from the start of the container. Length and content do not change
  while the library reads.
- A read returns fewer bytes only at the end of the container, and none past it.
- A failed, timed out or cancelled transfer **throws**. A short result would be
  read as a short file.
- The returned `Data` may be a slice; its `startIndex` need not be zero.
- `read(_:)` of several ranges reads one after the other by default. A source on
  a slow link should fetch them together: telemetry is scattered in small pieces.

Reads block, so call `inspect` and `SphericalMotionReader` on a queue made for
blocking work, not on the main thread or in Swift's cooperative pool.
``SphericalVideo`` does that itself.

```swift
/// A container that a server hands out in ranges. `fetch` is yours: it blocks
/// until it has the bytes, and throws when it cannot get them.
struct RemoteSource: SphericalByteSource {
    let length: Int64
    let fetch: @Sendable (Range<Int64>) throws -> Data

    func read(at offset: Int64, count: Int) throws -> Data {
        guard offset >= 0, offset < length, count > 0 else { return Data() }
        return try fetch(offset..<min(length, offset + Int64(count)))
    }
}
```

## Caching

Keep the request together with its layout. The same request over the same bytes
gets the same verdict:

```swift
/// What a caller keeps of a probe.
struct StoredProbe: Codable {
    let request: SphericalProbeRequest
    let layout: SphericalLayout?
}

/// The stored layout while the tracks and declarations are still the same, else
/// a new one.
func layout(
    for request: SphericalProbeRequest, stored: inout StoredProbe?, reading source: any SphericalByteSource
) throws -> SphericalLayout? {
    if let stored, stored.request == request { return stored.layout }
    let inspection = try request.inspect(reading: source)
    stored = StoredProbe(request: request, layout: inspection.layout)
    return inspection.layout
}
```

A request says nothing about the bytes, so key your store by something that
changes with the file, such as its size and modification date. A newer version
of the library may read a file differently; store the version you used if that
matters. A layout can hold the camera's serial number: treat the store as private.
To find stored stills, use ``SphericalFrameSpec/cacheKey``.

## Cancellation and errors

``SphericalVideo`` throws `CancellationError` for a cancelled task and never
delivers a result after that; a read that has begun ends first. `inspect` and
`SphericalMotionReader` are synchronous and only stop when your source throws.

| Error | When |
|---|---|
| ``SphericalInputError`` | a call was wrong: a URL that is not a file, tracks no file could have |
| ``SphericalMotionReadError`` | the telemetry is there but cannot be read |
| ``SphericalCompositionError`` | no composition can be made: a track is missing, or the device cannot run the kernels |
| ``SphericalCompositorError`` | a frame could not be drawn; it is the error of the player item, reader or export session |
| ``SphericalMetadataWriteError`` | a file cannot be tagged |
| `POSIXError`, errors of AVFoundation | a file cannot be read |

They are described in English for logs and are no `LocalizedError`:

```swift
/// The library's errors are in English, for logs: the words an app shows are its own.
func explain(_ error: any Error) -> String {
    switch error {
    case is CancellationError: "cancelled"
    case let error as SphericalInputError: "wrong input: \(error)"
    case let error as SphericalMotionReadError: error.description
    case let error as SphericalCompositionError: error.description
    case let error as SphericalCompositorError: error.description
    case let error as SphericalMetadataWriteError: "cannot be tagged: \(error)"
    default: error.localizedDescription
    }
}
```

For messages from the compositor and the preview, set a sink:
``SphericalLog/setSink(_:)``.
