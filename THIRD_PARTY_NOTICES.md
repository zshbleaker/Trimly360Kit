# Third-party notices

Trimly360Kit is MIT licensed, see [`LICENSE`](LICENSE). Parts of it were ported from or follow the work of other
projects, whose licences ask that their notices travel with the code. The file headers name the source too. Paths
below are under `Sources/Trimly360Kit/` unless they begin with `Tests/`.

## raw360-formats

The core upstream: https://github.com/freeKC/raw360-formats (Dart, by FreeKC). Ported from its `lib/src/`, `docs/`
and `test/`, function by function or rule by rule:

- `Probe/`: the decision of what a file is (`SphericalProbe.swift`, after `raw_360_detection.dart`).
- `Formats/`: the Insta360 calibration strings (`Insta360Calibration.swift`),
  the DJI camd box (`DJICamdBox.swift`) and the spherical metadata
  reader (`SphericalMetadata/SphericalVideoMetadataReader.swift`, after `spherical_probe.dart`).
- `Geometry/`: the frames and conventions (`SphericalMath.swift`, `Mat3.swift`), the lens calibration
  (`Lens/LensCalibration.swift`, after `dual_fisheye_calibration.dart`), the lens models and poses
  (`Lens/LensProjection.swift`), levelling (`Leveling.swift`), blending (`Lens/LensBlend.swift`), the source texture
  samplers (`RawSamplers.swift`, after `raw_sampler.dart`) and the GoPro EAC geometry (`GoProEACGeometry.swift`).
- `Rendering/SphericalKernel.swift`: the Metal kernels are the lens models, the blending and the samplers above, written
  once more for the GPU.
- `Tests/`: the synthetic file builders (MP4, Insta360, DJI and GoPro, from `test/fixtures/`), the test pattern with
  its inverse lens models (`Support/Stitching/PatternFrames.swift`, after `dual_fisheye_frames.dart` and
  `raw_frames.dart`), the CPU stitcher (`Support/Stitching/ReferenceStitcher.swift`, after `stitchRawRgba` in
  `raw_sampler.dart`), and the tests and expected values that come with the ported code, including the calibration
  values of an Insta360 X3 and a DJI Osmo 360 that raw360-formats publishes.

```
MIT License

Copyright (c) 2026 FreeKC

Permission is hereby granted, free of charge, to any person obtaining a copy
of this software and associated documentation files (the "Software"), to deal
in the Software without restriction, including without limitation the rights
to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
copies of the Software, and to permit persons to whom the Software is
furnished to do so, subject to the following conditions:

The above copyright notice and this permission notice shall be included in all
copies or substantial portions of the Software.

THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE
SOFTWARE.
```

raw360-formats itself follows the work of the three projects below, whose notices it asks to pass on.

The Insta360 trailer reader and the protobuf reader, which were here in 2.0.0, are now in
[TrimlyMediaKit](https://github.com/zshbleaker/TrimlyMediaKit), which carries their notices.

## max2-reframe-resolve

`Geometry/GoProEACGeometry.swift`: the face table of the GoPro EAC tracks and the formulas that sample them are ported
from `proto/eac.py` of https://github.com/Sean-McConnachie/max2-reframe-resolve, through raw360-formats (Python there,
Swift here, with pixel centres at half pixels), and written once more in Metal in `Rendering/SphericalKernel.swift`. The expected sample positions in its tests come from the same source.

```
MIT License

Copyright (c) 2026 Sean McConnachie

Permission is hereby granted, free of charge, to any person obtaining a copy
of this software and associated documentation files (the "Software"), to deal
in the Software without restriction, including without limitation the rights
to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
copies of the Software, and to permit persons to whom the Software is
furnished to do so, subject to the following conditions:

The above copyright notice and this permission notice shall be included in all
copies or substantial portions of the Software.

THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE
SOFTWARE.
```

## OSVplat

`Geometry/Lens/LensProjection.swift`, `djiLensRotation`: the pose of a DJI Osmo 360 lens from its yaw, pitch and roll is
ported from `world_to_cam` in `scripts/osmo_fisheye.py` of https://github.com/pgodlews/OSVplat (without its final
mirroring). The layout of the camd records read in `Formats/DJICamdBox.swift` follows its
`docs/osmo360-telemetry.md` and `scripts/osv_meta.py`.

```
MIT License

Copyright (c) 2026 Piotr Godlewski

Permission is hereby granted, free of charge, to any person obtaining a copy
of this software and associated documentation files (the "Software"), to deal
in the Software without restriction, including without limitation the rights
to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
copies of the Software, and to permit persons to whom the Software is
furnished to do so, subject to the following conditions:

The above copyright notice and this permission notice shall be included in all
copies or substantial portions of the Software.

THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE
SOFTWARE.
```

## GyroView

`Geometry/Lens/LensProjection.swift` (`lensPose`, `mirroredRoll`) and `Geometry/Leveling.swift` (`bodyFrame`,
`downBodyFromAccelerometer`): the Insta360 lens pose convention, the forward direction of Insta360 Studio and the
axes of the IMU follow what GyroView measured and documented (`docs/FORMAT.md`, `docs/adr/`) at
https://github.com/bubo-squared/GyroView.

```
MIT License

Copyright (c) 2026 Bubo²

Permission is hereby granted, free of charge, to any person obtaining a copy
of this software and associated documentation files (the "Software"), to deal
in the Software without restriction, including without limitation the rights
to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
copies of the Software, and to permit persons to whom the Software is
furnished to do so, subject to the following conditions:

The above copyright notice and this permission notice shall be included in all
copies or substantial portions of the Software.

THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE
SOFTWARE.
```

## Facts taken from other projects, without code

Field numbers, box layouts, key names and value lists were looked up in the following. No code of these projects is
in this repository.

- telemetry-parser (https://github.com/AdrianEddy/telemetry-parser, MIT or Apache-2.0): the protobuf field numbers of
  the Insta360 metadata, its larger IMU sample layout, and the field names and colour mode values of DJI's records.
- insta360-rs (https://github.com/OpenSpeleo/insta360-rs, Apache-2.0): the indexed trailer and the fields of newer
  Insta360 cameras. One test vector is the minimal indexed-tail example of its format document.
- gpmf-parser (https://github.com/gopro/gpmf-parser, Apache-2.0 or MIT): the documentation of GoPro's GPMF format
  and of its settings values.
- google/spatial-media (https://github.com/google/spatial-media, Apache-2.0): the RFCs of the Spherical Video V1 and
  V2 boxes.
- ExifTool (https://exiftool.org): where some cameras keep their serial number and colour mode.
