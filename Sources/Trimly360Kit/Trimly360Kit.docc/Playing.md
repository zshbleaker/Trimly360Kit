# Playing

A composition that stitches, a preview that follows the finger, gestures and
stills.

## A composition

``SphericalComposition/playableAsset(from:layout:audio:)`` gathers the lens
tracks, disabled ones included, into an asset that keeps their ids and times.
``SphericalComposition/videoComposition(for:layout:liveView:previewFrames:renderSize:configuration:)``
stitches it, in the colour its `configuration` says. The asset of a local file is ``SphericalVideo/asset``, if it was opened with
`keepingAsset: true`; the file then stays open as long as the value or the asset is in
use. If you open a raw recording yourself, do it with
``SphericalAssetProbe/assetOptions(pathExtension:)``.
For an export, see <doc:Rendering>.

```swift
let playable = try await SphericalComposition.playableAsset(from: asset, layout: layout)
let view = LiveSphericalView()
let composition = try await SphericalComposition.videoComposition(
    for: playable, layout: layout, liveView: view,
    renderSize: SphericalComposition.previewRenderSize, configuration: SphericalRenderConfiguration.sourceColor
)
let item = AVPlayerItem(asset: playable)
item.videoComposition = composition
```

The composition asks its ``LiveSphericalView`` for the view of every frame:

```swift
/// Turns the picture of a composition that reads `view`, and keeps it so.
func look(_ view: LiveSphericalView<Never>, to direction: SphericalView, at seconds: Double) {
    view.draft = .point(direction, on: view.editTarget(at: seconds), at: seconds)
    view.commitDraft()
}
```

`Never` stands for the ids of clips, which this video does not have. Where parts of a
video look their own way, `ClipID` is your identifier of such a part: make a
`LiveSphericalView<Clip.ID>()` and set its ``LiveSphericalView/timeline``. Every edit and
recording comes back with the same ids.

Any other ``SphericalViewSource`` will do as well, for a view that comes from
somewhere else:

```swift
/// Turns once round the horizon, whoever asks.
struct Turntable: SphericalViewSource {
    let secondsPerTurn: Double
    var motion: SphericalMotionCorrection? { nil }

    func view(at seconds: Double) -> SphericalView {
        SphericalView(yawDegrees: seconds / secondsPerTurn * 360)
    }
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
    asset: AVAsset, layout: SphericalLayout, frames: SphericalPreviewFrames, liveView: any SphericalViewSource
) async throws -> (item: AVPlayerItem, composition: AVVideoComposition) {
    let playable = try await SphericalComposition.playableAsset(from: asset, layout: layout)
    let composition = try await SphericalComposition.videoComposition(
        for: playable, layout: layout, liveView: liveView, previewFrames: frames,
        renderSize: SphericalComposition.previewRenderSize, configuration: SphericalRenderConfiguration.sourceColor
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

A device may also be too slow for the frames the composition stitches itself, as an
Apple TV is for two 3840 × 3840 lenses.
``SphericalPreviewFrames/halvesLargeFisheyes`` makes it stitch from halves of them; it
is on by default on tvOS only.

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
the preview takes over the drawing or gives it back. A ``SphericalViewingPlayer`` has
both already.

## Gestures

`sphericalLookGestures(enabled:session:context:cropWidth:onHoldChanged:)` adds
drag, pinch, double tap and, on the Mac, the scroll wheel to the view over the
picture. They turn a ``SphericalLookPlayer``. Which protocol you conform to depends on
what becomes of a drag:

| A drag | Conform to | You write |
|---|---|---|
| only turns the picture | ``SphericalViewingPlayer`` | the player, the live view, the frames and the composition, as properties |
| is stored, as one view for a time | ``SphericalNonRecordingLookPlayer`` | how a drag is shown and ends |
| made while playing is recorded as a motion of the view | ``SphericalLookPlayer`` | the recording as well |

The compiler takes the player's `ClipID` from the members you write.

The first is all that a viewer or a file preview needs. `previewItem` is the function
from above:

```swift
/// A player to look around in a 360° video with. It stores nothing.
@MainActor
final class Viewer: SphericalViewingPlayer {
    let player = AVPlayer()
    let liveView = LiveSphericalView()
    let frames = SphericalPreviewFrames()
    private(set) var composition: AVVideoComposition?

    func show(_ asset: AVAsset, layout: SphericalLayout) async throws {
        observeSphericalPreviewMode()
        let made = try await previewItem(asset: asset, layout: layout, frames: frames, liveView: liveView)
        composition = made.composition
        player.replaceCurrentItem(with: made.item)
    }

    func steady(_ motion: SphericalMotionCorrection?) {
        liveView.motion = motion
        redrawSphericalPicture()
    }

    func close() {
        frames.setModeObserver(nil)
        player.replaceCurrentItem(with: nil)
        frames.removeAll()
    }
}

/// Lies over the picture: drag to look around, pinch or scroll to zoom, double-tap
/// to look ahead again.
struct LookLayer: View {
    let viewer: Viewer
    @State private var session = SphericalLookSession()

    var body: some View {
        Color.clear
            .contentShape(Rectangle())
            .sphericalLookGestures(enabled: true, session: session, context: viewer.sphericalLookContext)
            .onDisappear { session.cancel(in: viewer.sphericalLookContext) }
    }
}
```

``SphericalViewingPlayer/redrawSphericalPicture()`` is for changes you make to the
live view yourself, such as the stabilization. If something follows the view, such as
a label with the direction or a display clock of your own that rests while nothing
moves, implement ``SphericalViewingPlayer/sphericalPictureChanged()``: it is called
before every redraw. `Examples/VideoInspector` is a whole app around such a player.

For a sphere around the viewer on visionOS, see ``SphericalImmersivePicture``.

## Stills

``SphericalStillComposition/frontThumbnail(from:layout:maximumSize:configuration:)``
gives the first frame, straight ahead. For other views and times,
``SphericalStillComposition/stitch(from:spec:context:views:size:configuration:)``
makes an asset and composition for an `AVAssetImageGenerator` or `AVAssetReader`,
and a ``SphericalViewAtlas`` renders several views from one decode. Run the stills
of 360° files through one ``SphericalDecodeGate``: each takes hundreds of
megabytes while it is decoded.

For a filmstrip, `AVAssetImageGenerator` can ignore both time tolerances
when rendering a composition. Use `SphericalKeyframeTimes.resolver(track:maximumOffset:)`
with a lens track and the largest allowed shift in seconds. Apply the returned
function to each requested time off the main thread. It targets the middle
of the key frame’s display interval so rounding cannot select the previous
frame. Keep exact requests unchanged.
