# VideoInspector

A small SwiftUI app for macOS and iOS that uses Trimly360Kit and system
frameworks only. It opens a video and shows:

- the verdict, with its reason when there is no layout,
- the video tracks, the projection and where the lens calibration came from,
- which source pixels show a given direction,
- a thumbnail of the front view,
- the picture, which you can drag, pinch and scroll,
- the telemetry, read only when you press the button, and stabilization and
  horizon lock made from it.

Serial numbers are hidden until you ask for them.

## Running it

Open `VideoInspector.xcodeproj` and run the scheme on a Mac. For an iPhone or
iPad, copy `Local.xcconfig.example` to `Local.xcconfig` first and fill in your
Team ID. The package is used from this checkout.

From a terminal, without signing:

```sh
xcodebuild build -project VideoInspector.xcodeproj -scheme VideoInspector \
    -destination 'generic/platform=iOS' CODE_SIGNING_ALLOWED=NO
```

## Where to look

| | |
|---|---|
| `App/Inspector.swift` | opening a file, telemetry, thumbnail |
| `App/PickedFile.swift` | security-scoped access |
| `App/Player/SphericalPlayer.swift` | the composition, the view, redrawing a paused frame |
| `App/Player/PlayerSurface.swift` | the preview layer that follows a drag |
| `App/Views/FileFacts.swift` | what probing found, and the sampler |
