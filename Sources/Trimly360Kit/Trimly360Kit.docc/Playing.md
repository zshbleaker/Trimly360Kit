# Playing

A composition that stitches, a preview that follows the finger, gestures and
stills.

## A composition

``SphericalComposition/playableAsset(from:layout:audio:)`` gathers the lens
tracks, disabled ones included, into an asset that keeps their ids and times.
``SphericalComposition/videoComposition(for:layout:liveView:equirectangular:viewportTangentScale:atlas:previewFrames:supersamples:exportTimeRange:renderSize:configuration:)``
stitches it. Open a raw recording with
``SphericalAssetProbe/assetOptions(pathExtension:)``.

```swift
let playable = try await SphericalComposition.playableAsset(from: asset, layout: layout)
let view = LiveSphericalView()
let composition = try await SphericalComposition.videoComposition(
    for: playable, layout: layout, liveView: view,
    renderSize: SphericalComposition.previewRenderSize
)
let item = AVPlayerItem(asset: playable)
item.videoComposition = composition
```

The composition asks its ``LiveSphericalView`` for the view of every frame:

```swift
/// Turns the picture of a composition that reads `view`, and keeps it so.
func look(_ view: LiveSphericalView, to direction: SphericalView, at seconds: Double) {
    view.draft = .point(direction, on: view.editTarget(at: seconds), at: seconds)
    view.commitDraft()
}
```

## A preview that follows the finger

`AVPlayer` asks a compositor for a frame about a quarter of a second before it
shows it, so a picture turned in the compositor lags behind a drag. Give the
composition a ``SphericalPreviewFrames`` and put the layer of a
``SphericalPreviewPresenter`` over the `AVPlayerLayer`: then the presenter
stitches each frame when it is shown, through the view of that moment. Not on
tvOS.

```swift
/// An item whose preview follows the finger. Keep `frames` and `liveView` as
/// long as the player, and use the same two for every item.
@MainActor
func previewItem(
    asset: AVAsset, layout: SphericalLayout, frames: SphericalPreviewFrames, liveView: LiveSphericalView
) async throws -> (item: AVPlayerItem, composition: AVVideoComposition) {
    let playable = try await SphericalComposition.playableAsset(from: asset, layout: layout)
    let composition = try await SphericalComposition.videoComposition(
        for: playable, layout: layout, liveView: liveView, previewFrames: frames,
        renderSize: SphericalComposition.previewRenderSize
    )
    let item = AVPlayerItem(asset: playable)
    item.videoComposition = composition
    // How the preview learns which composed frame is on screen.
    item.add(SphericalPreviewOutput.make())
    return (item, composition)
}
```

Attach the presenter once its view is in a window, with a display link of that
screen (``SphericalPreviewPresenter/attach(player:source:makeDisplayLink:)``),
set ``SphericalPreviewPresenter/pixelWidth`` when the layer is resized, and
suspend it in the background. It hides its layer whenever the composition
stitches instead, which it does when the lens frames of the look-ahead would not
fit in memory: they are hundreds of megabytes for an 8K recording.

A change of the view or of the stabilization shows on the next frame while
playing. A paused frame has to be drawn again, and how depends on who drew it:

```swift
/// Draws the picture again after the view or the stabilization changed.
@MainActor
func redraw(frames: SphericalPreviewFrames, player: AVPlayer, composition: AVVideoComposition) {
    if frames.isPresenting {
        frames.noteViewChanged()
    } else if player.rate == 0 {
        // The object you made, not the one read back from the item: the item
        // ignores a composition equal to the one it has.
        player.currentItem?.videoComposition = composition
    }
}
```

Call it too from ``SphericalPreviewFrames/setModeObserver(_:)``, which fires when
the preview takes over the drawing or gives it back.

## Gestures

`sphericalLookGestures(enabled:session:context:cropWidth:onHoldChanged:)` adds
drag, pinch, double tap and, on the Mac, the scroll wheel to the view over the
picture. Implement ``SphericalLookPlayer`` over your player; a player that never
records answers false to `sphericalLookRecords` and leaves the recording methods
empty. `Examples/VideoInspector` has a complete one. For a sphere around the viewer on
visionOS, see ``SphericalImmersivePicture``.

## Stills

``SphericalStillComposition/frontThumbnail(from:layout:maximumSize:configuration:)``
gives the first frame, straight ahead. For other views and times,
``SphericalStillComposition/stitch(from:spec:context:views:size:configuration:)``
makes an asset and composition for an `AVAssetImageGenerator` or `AVAssetReader`,
and a ``SphericalViewAtlas`` renders several views from one decode. Run the stills
of 360° files through one ``SphericalDecodeGate``: each takes hundreds of
megabytes while it is decoded.
