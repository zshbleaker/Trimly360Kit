# Contributing

## Layout

```text
Package.swift
Sources/Trimly360Kit/     the dynamic library; depends on the package TrimlyMediaKit (its own repository)
  Geometry/               maths, lens models and calibration values, one view, projections of an output
  Model/                  what a file holds: the layout, and where a direction is in it
  Formats/                calibration, gravity, attitude and projection tags in files
  Motion/                 attitude and gravity over time, stabilization
  Probe/                  from tracks and bytes to a layout: requests, rules, outcomes
  Path/                   the view over time: paths, clip timeline, recording, the live view
  Export/                 what is written: export modes and sizes, render and still specs, audio choice
  Rendering/              the stitch: kernels, compositor, composition, colour
  Preview/                a preview that draws its frames itself, so that a drag is not late
  Stills/                 thumbnails, analysis frames, several views at once
  Interaction/            look gestures, and a picture that surrounds the viewer
  Apple/                  files and assets: opening one, making a request from an `AVAsset`
  Resources/              the privacy manifest, the only resource
  SphericalLog.swift      where messages go
Tests/Trimly360KitTests/  tests that may use @testable, in folders named like those above
Tests/PublicAPITests/     what a caller can do with a plain import
Examples/VideoInspector/  a SwiftUI app for macOS and iOS
Tools/                    test script
```

The DocC catalog is in `Sources/Trimly360Kit/Trimly360Kit.docc`.

## Order of the layers

The folders of the library depend on each other in one direction only. A folder
may name the types of its own and of the folders on its line, and
`SphericalLog.swift`, which every folder may use. Subfolders count as their folder.

| Folder | May use |
|---|---|
| `Geometry/` | nothing |
| `Model/` | Geometry |
| `Formats/` | Geometry, Model |
| `Motion/` | Geometry, Model, Formats |
| `Probe/` | Geometry, Model, Formats |
| `Path/` | Geometry, Motion |
| `Export/` | Geometry, Model, Motion, Path |
| `Rendering/` | Geometry, Model, Motion, Path, Export |
| `Preview/` | Geometry, Model, Motion, Path, Export, Rendering |
| `Stills/` | Geometry, Model, Motion, Path, Export, Rendering |
| `Interaction/` | Geometry, Model, Motion, Path, Export, Rendering, Preview |
| `Apple/` | Geometry, Model, Formats, Motion, Probe |

So reading a file and computing geometry knows nothing of paths, exports, drawing
or gestures. `LayerOrderTests` holds this table and reads it against the sources:
a new folder gets a line in the table there and here. It lists the few uses that
still break the order; one that goes away has to be struck from the list, and none
is added. The test sees the names of types, not the members that an extension in
one folder adds to a type of another, so put such an extension where its callers
may see it.

## Testing

```sh
Tools/test.sh               # all tests, on this Mac
Tools/test.sh --asan        # under AddressSanitizer
Tools/test.sh --tsan        # under ThreadSanitizer
Tools/test.sh --platforms   # compile for iOS, tvOS and visionOS devices
Tools/test.sh --example     # build the example app for macOS and iOS
```

Tests that stitch need a GPU that compiles the kernels. On a machine without one,
such as some hosted runners, they are skipped and say so, and the rest still runs;
`TRIMLY360KIT_TESTS_WITHOUT_GPU=1` shows what that leaves.

A fix starts with a test that fails for the reason of the fault. Tests use Swift
Testing.

Code in the README and in the documentation has to stand, line for line, in a test
under `Tests/PublicAPITests`, and `DocumentationTests` compares them. Change the
test and the text together.

## Rules that must not be lost

**Stored encodings stay.** Callers keep these values in their own files and
databases: `SphericalProbeRequest`, `SphericalLayout` with everything in it
(calibration, face geometry, bounds), `SphericalView`, `SphericalViewPath`,
`SphericalStabilization`, `SphericalExportMode` with the text of `ReframedAspect`
and `ReframedResolution`, `SphericalFrameSpec` and the raw values of the enums in
them. Keys, raw values and defaults for missing keys do not
change, and an older record keeps decoding. `StoredEncodingTests` and the Codable
tests hold the bytes. `SphericalFrameSpec.cacheKey` names stored pictures: change
its version only when a still has to look different, because every stored still is
then rendered again.

**Reads stay bounded.** Every read of a file has an upper limit and a damaged
file does not raise it. Probing reads a small part of a file, never its telemetry.
A new read says what it costs in the documentation, and a changed limit is a change
of behaviour.

**One kernel per library.** Each Core Image kernel in `SphericalKernel.swift` is
compiled from its own source string. Compiled together, a `CIContext` that has
rendered one of them draws the others black.

**No resource but the privacy manifest.** An app can then embed the framework and
leave the package's resource bundle out. Do not add resources or use
`Bundle.module`.

**No serial numbers in messages.** A serial number identifies one person's camera.
It goes into layouts and `CameraBody`, never into `SphericalLog`, errors or
descriptions, and neither do names of files or paths.

## Test data

Files and bytes in the tests are made up by the tests themselves, or are free to
publish under the license of this repository, with their origin noted.

Never put footage from a real camera, or anything copied out of it, into a
commit, an issue or a pull request: camera files carry serial numbers,
calibration of one particular camera, times and often GPS positions. To report a
file that is read wrongly, describe the camera, the recording mode, the track
sizes and the names of the boxes, or build a small file with invented values that
shows the same.

## Changes

- Behaviour that callers can see is a promise: formulas, units, coordinate
  systems, track order, read limits and fallbacks. Say in `CHANGELOG.md` when one
  changes, and which cameras or files it affects.
- Make something `public` only when a caller outside of the package needs it,
  give it a documentation comment that says what the caller must know, and use it
  in a test in `PublicAPITests`.
- A decision that belongs to one product, such as which sizes it offers, what its
  list marks or where its panel stands, is a parameter or stays in that product.
- What a file is, its geometry and its telemetry are found out without AVFoundation's
  decoders, Core Image or a GPU. Only `Rendering/`, `Preview/`, `Stills/` and
  `Interaction/` render.
- A formula in `SphericalKernel.swift` has a twin in Swift under `Geometry/`.
  Change both; the tests compare them. Each kernel is compiled from its
  own source string.
- A value read from a file is checked before it is used in arithmetic, an index
  or a conversion. A damaged file never traps.

## Style

- English. File headers say why the file exists. Comments are short and state what
  the code cannot show.
- Swift 6 language mode, no default actor isolation, no third-party dependencies.
- At most 10 Swift files in a directory, and under 1000 lines in a file.
- No `print`. Messages go to `SphericalLog`, without names of files, paths or serial
  numbers.
- Errors describe themselves in English for logs. They are no `LocalizedError`: the
  words an app shows are the app's.

## Releasing

1. In `CHANGELOG.md`, put the changes under the new version and its date, and add
   the link to the release at the bottom. Say which cameras or files a change of
   behaviour affects.
2. Begin the entry of every release after the first with what the same file can
   now give, as described under "What hosts cache" below.
3. Run `Tools/test.sh`, `Tools/test.sh --asan` and `Tools/test.sh --tsan`.
4. Run `Tools/test.sh --platforms` and `Tools/test.sh --example`.
5. Tag the commit with the bare version, such as `1.0.0`, and push the tag. A tag
   that has been pushed is never moved.
6. Make a GitHub release of the tag, with the changelog entries as its notes.

A new case of a public enum breaks the exhaustive switches of callers, so it waits
for a major version.

### What hosts cache

Hosts keep what the library found in a file, so they need to know what to drop
after an update. Every release answers each of these, on a line of its own, for a
file that has not changed:

```markdown
- Probe results (layout, calibration, camera body): unchanged.
- Telemetry (samples, clock origin, axes, fusion): changed for GoPro `.360`
  files, whose samples start one frame later.
- Default colour and frame timing: unchanged.
```

Write `unchanged`, or `changed` with the cameras or files affected and what is
different. None of the three is left out, also when nothing changed: a missing
line cannot be told from a forgotten one. A read limit that lets a file give more
or less than before counts as a change.
