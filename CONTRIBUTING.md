# Contributing

## Layout

```text
Package.swift
Sources/Trimly360Kit/     the library, one target and one dynamic product
  Probe/                  from tracks and bytes to a layout: requests, rules, outcomes
  Formats/                what each camera and each MP4 box says
  Model/                  layouts, lens calibration, gravity over time, views, export modes
  Geometry/               frames, lens models, levelling, where a direction is in the source
  Motion/                 the camera's attitude: readers, fusion, evaluation, stabilization
  Path/                   the view over time: keys, recording a drag, storing it
  Rendering/              the stitch: kernels, compositor, composition, colour
  Preview/                a preview that draws its frames itself, so that a drag is not late
  Stills/                 thumbnails, analysis frames, several views at once
  Interaction/            look gestures, and a picture that surrounds the viewer
  IO/                     byte sources
  Apple/                  files and assets: opening one, making a request from an `AVAsset`
  Resources/              the privacy manifest, the only resource
Tests/Trimly360KitTests/  tests that may use @testable
Tests/PublicAPITests/     what a caller can do with a plain import
Tools/                    test script
```

## Testing

```sh
Tools/test.sh               # all tests, on this Mac
Tools/test.sh --asan        # under AddressSanitizer
Tools/test.sh --tsan        # under ThreadSanitizer
Tools/test.sh --platforms   # compile for iOS, tvOS and visionOS devices
```

Tests that stitch need a GPU that compiles the kernels. On a machine without one,
such as some hosted runners, they are skipped and say so, and the rest still runs;
`TRIMLY360KIT_TESTS_WITHOUT_GPU=1` shows what that leaves.

A fix starts with a test that fails for the reason of the fault. Tests use Swift
Testing.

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
- What a file is, its geometry and its telemetry are found out without AVFoundation's
  decoders, Core Image or a GPU. Only `Rendering/`, `Preview/`, `Stills/` and
  `Interaction/` render.
- A formula in `SphericalKernel.swift` has a twin in Swift under `Geometry/` or
  `Formats/`. Change both; the tests compare them. Each kernel is compiled from its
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
