# Geometry and telemetry

Coordinates, matrices, lens units and time, for a renderer of your own.

## The view frame

Every direction is a unit vector with x to the right, y **down** and z forward,
relative to the levelled front of the video.

```text
              z  forward
             ╱
            ╱
           o───────▶  x  right
           │
           │
           ▼
           y  down
```

A ``SphericalView`` has a yaw (positive to the right), a pitch (positive up) and
a horizontal field of view, in degrees. Its rotation is
`Ry(yaw) · Rx(pitch)`, with no roll. The middle of the picture is that rotation
applied to (0, 0, 1), which is (sin yaw · cos pitch, −sin pitch,
cos yaw · cos pitch).

## Matrices

``Mat3`` is row-major and takes column vectors: `v′ = M · v`.
``SphericalGeometry/viewToInputs`` turns a view direction into the frame of each
input, already levelled: two for a fisheye pair (lens frame: x along the columns
of the lens picture, y along its rows, z the optical axis), one for a GoPro (the
cube face frame, with y **up**, so its determinant is −1 and it is no rotation and
has no quaternion), the identity for a stitched picture. To look elsewhere,
multiply the rotation of the view on the right: `viewToInputs[i] * look`.

## Source pixels

A sample is a place in a video track, in continuous pixels from the top-left
corner; the centre of the first pixel is (0.5, 0.5). Read it bilinearly.

An equirectangular picture covers longitude −180° (left) to 180° (right) and
latitude 90° (top) to −90° (bottom). ``EquirectBounds`` says what is cropped, as
fractions of the whole sphere.

```text
         −180°      −90°       0°       90°      180°
   90°    ┌──────────┬──────────┬──────────┬──────────┐
          │          │          │          │          │
    0°    ├── back ──┼── left ──┼─ front ──┼─ right ──┤
          │          │          │          │          │
  −90°    └──────────┴──────────┴──────────┴──────────┘
```

``SphericalSampler`` answers, for one direction, which pixels of which track show
it and with what weight, with lens models, face table, overlaps and blending in
it. Use it to check a renderer; it is far too slow to draw frames.

```swift
/// The source pixels in the middle of the picture when looking to `view`.
func source(
    of view: SphericalView, layout: SphericalLayout, tracks: [SphericalProbe.VideoTrack]
) -> [SphericalSampler.Sample] {
    let yaw = view.yawDegrees * .pi / 180, pitch = view.pitchDegrees * .pi / 180
    let direction = (Mat3.rotationY(yaw) * Mat3.rotationX(pitch)).apply(Vec3(0, 0, 1))
    return SphericalSampler(layout: layout, tracks: tracks)?.samples(for: direction) ?? []
}
```

## Lens units

A ``LensCalibration`` is in pixels of a **calibration canvas**, not of the video.
The canvas has one area per lens, side by side, `areaWidth` × `areaHeight` each,
and is the same for every frame size of a camera.

```text
   ┌───────────── areaWidth ─────────────┬──────────────────────────┐
   │        lens 0                       │        lens 1            │
   │     ┌─ frameRect(ofLens: 0) ─┐      │     ┌──────────────┐     │
   │     │        (cx, cy)        │      │     │   (cx, cy)   │     │
   │     └────────────────────────┘      │     └──────────────┘     │
   └─────────────────────────────────────┴──────────────────────────┘
```

``LensCalibration/frameRect(ofLens:)`` is the part a track shows. A canvas point
`p` is at `(p − rect.origin) / rect.size` of the lens's picture.

- `cx`, `cy`, `fx`, `fy` and `radius` are canvas pixels.
- `yaw`, `pitch`, `roll`, `maxTheta`, `blendStart` and `blendEnd` are degrees.
- A nil parameter is one the model does not have, not zero.
- ``LensModel`` has the formulas of the three models.

A lens weighs 1 up to `blendStart` degrees off its axis, fades to 0 at
`blendEnd`, and the two weights are made to add up to 1.

## Time

All times are seconds on the clock of the source video: the keys of a
``SphericalViewPath``, the samples of the telemetry, the drafts of a
``LiveSphericalView``. The playable asset keeps the times of the file. The first
telemetry sample of a recording can lie before zero.

## Telemetry

``SphericalMotionReader/read(_:layout:)`` gives a ``SphericalMotionTrack`` (the
camera's attitude, a unit quaternion from the camera's frame to the world, in
`simd_quatd`'s order: x, y, z, then the real part w) and, for a GoPro, its
gravity. The frame of the camera is the one ``SphericalGeometry/motionMount`` leads
into: an Insta360's body, an Osmo 360's IMU, a GoPro's image. Either part can be
missing; gravity levels a picture but cannot stabilize it. A track or timeline
that was cut short gives nothing after its end.

To follow the attitude instead of the fixed levelling, replace the mount: with
`m` from
``SphericalMotionData/cameraFromView(at:geometry:stabilized:horizonLocked:)``,
input i is turned by `viewToInputs[i] * motionMount.transposed * m`.

With the built-in renderer, give it the correction instead:

```swift
/// Where the camera pointed at `seconds`, and a picture that is held still.
func steady(
    _ liveView: LiveSphericalView, layout: SphericalLayout, motion: SphericalMotionData?, at seconds: Double
) -> simd_quatd? {
    let settings = SphericalStabilization(stabilize: true, horizonLock: true)
    liveView.motion = SphericalMotionCorrection.resolve(settings, layout: layout, data: motion)
    return motion?.track?.attitudeIfCovered(at: seconds)
}
```
