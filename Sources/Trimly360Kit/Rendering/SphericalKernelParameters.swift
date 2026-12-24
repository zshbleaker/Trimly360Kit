//
//  SphericalKernelParameters.swift
//  Trimly360Kit
//
//  What the GPU stitch reads besides its textures, computed on the CPU from
//  a `SphericalLayout`: the kernel to run, and its arguments in order. The
//  kernel (`SphericalKernel.swift`) is a transcription of `LensProjection`,
//  `GoProEACGeometry.samples` and `EquirectangularSampler`; this file is the
//  one place that says which number of the Swift goes in which slot of the
//  Metal, so the two sides cannot drift apart silently. The matrices are
//  per layout (`SphericalLayout.geometry`), multiplied by the user's view
//  each frame — a 3 × 3 product, the kernel itself only multiplies.
//
//  Pure: Foundation only; the kernel's caller turns `KernelArgument`s into
//  `CIVector`s.
//

import Foundation

/// One argument of the stitch kernel after its samplers: a scalar or a
/// vector of 2 to 4 components (`float`, `float2`, `float3`, `float4`).
nonisolated enum KernelArgument: Hashable, Sendable {
    case scalar(Double)
    case vector([Double])
}

/// Which of the three kernels a layout runs.
nonisolated enum SphericalKernelKind: String, CaseIterable, Hashable, Sendable {
    /// Two fisheye lenses, both models: `sphericalFisheye`.
    case fisheye = "sphericalFisheye"
    /// The two EAC tracks of a GoPro: `sphericalEAC`.
    case eac = "sphericalEAC"
    /// A stitched equirectangular picture: `sphericalEquirect`.
    case equirectangular = "sphericalEquirect"

    /// The kernel's function name in the Metal source.
    var functionName: String { rawValue }
}

/// What every output pixel of a render looks in: the viewport of a view, or
/// the whole sphere.
nonisolated enum SphericalOutputProjection: Hashable, Sendable {
    /// `halfWidthScale` narrows the viewport's plane for a frame of another
    /// aspect (`SphericalExportMode.viewportTangentScale`: a 9:16 reframe is
    /// the centre of the 16:9 view). It belongs to the render, not to the
    /// view, which is what a path stores.
    case viewport(SphericalView, halfWidthScale: Double = 1)
    case equirectangular

    /// The viewport's mapping from pixels to rays; nil for the whole sphere.
    var viewportProjection: ViewportProjection? {
        guard case let .viewport(view, halfWidthScale) = self else { return nil }
        return view.projection.scalingHalfWidth(by: halfWidthScale)
    }
}

/// The constant part of a stitch: the layout's kernel and the arguments that
/// do not depend on the view. Built once per composition, read per frame.
nonisolated struct SphericalKernelParameters: Hashable, Sendable {
    let kind: SphericalKernelKind
    /// The textures the kernel samples, by the video track that delivers each:
    /// two for a fisheye pair (the same track twice for a side-by-side frame)
    /// and for a GoPro, one for a stitched picture. Nil asks for the first
    /// video track of the asset.
    let textureTrackIDs: [Int32?]
    /// The layout's rotations, mount and texture regions, read once.
    let geometry: SphericalGeometry
    /// The view-independent rotation of each lens (`viewToInputs`). The user's
    /// view is multiplied in on the right each frame. A GoPro's read gravity
    /// (`SphericalMotionCorrection`, `.gravity`) replaces its rotation at the
    /// requested source time.
    var layoutRotations: [Mat3] { geometry.viewToInputs }
    /// Each lens's rotation is `lensFromCamera · motionMount` without motion.
    var motionMount: Mat3 { geometry.motionMount }
    /// Each layout rotation with the mount taken off: from the camera's frame to the lens's.
    let lensFromCamera: [Mat3]
    /// The source's pixels per radian at its densest, per pixel of texture
    /// width (`sourcePixelsPerRadian(textureWidth:)`, `SphericalSupersampling`).
    let sourceAngularDensity: Double
    /// The kernel's per-layout arguments after the output and the rotations.
    private let constants: [[KernelArgument]]

    /// Model codes of the fisheye kernel.
    static func modelCode(_ model: LensModel) -> Double {
        switch model {
        case .mei: 0
        case .equidistant: 1
        case .kannalaBrandt: 2
        }
    }

    init(layout: SphericalLayout) {
        let fixed = layout.geometry
        geometry = fixed
        switch layout {
        case let .dualFisheye(source, calibration):
            kind = .fisheye
            switch source {
            case let .sideBySide(trackID):
                textureTrackIDs = [trackID, trackID]
            case let .twoTracks(lens0, lens1):
                textureTrackIDs = [lens0, lens1]
            }
            let shared: [KernelArgument] = [.vector([
                Self.modelCode(calibration.model), calibration.maxTheta, calibration.blendStart, calibration.blendEnd,
            ])]
            let lenses: [[KernelArgument]] = (0..<2).map { index in
                let region = fixed.regions[index]
                let regionArgument = KernelArgument.vector([region.x, region.y, region.width, region.height])
                guard let rect = calibration.frameRect(ofLens: index) else {
                    // A lens the calibration lacks: no focal length, over its whole area.
                    return [
                        .vector([0, 0, 0, 0]), .vector([0, 0, 0, 0]), .vector([0, 0, 0, 0]),
                        .vector([Double(index) * calibration.areaWidth, 0, calibration.areaWidth, calibration.areaHeight]),
                        regionArgument,
                    ]
                }
                let lens = calibration.lenses[index]
                // An equidistant lens has no focal lengths: its radius takes fx's slot.
                let focalX = calibration.model == .equidistant ? (lens.radius ?? 0) : (lens.fx ?? 0)
                return [
                    .vector([lens.cx, lens.cy, focalX, lens.fy ?? 0]),
                    .vector([lens.xi ?? 0, lens.k1, lens.k2, lens.k3]),
                    .vector([lens.k4, lens.k5, lens.p1, lens.p2]),
                    .vector([rect.x, rect.y, rect.width, rect.height]),
                    regionArgument,
                ]
            }
            constants = [shared] + lenses
        case let .goProEAC(geometry, faceTracks):
            kind = .eac
            textureTrackIDs = [faceTracks.first, faceTracks.second]
            constants = [[
                .vector([Double(geometry.face), Double(geometry.half), Double(geometry.middle), Double(geometry.right)]),
                .vector([Double(geometry.trackWidth), Double(geometry.trackHeight), Double(geometry.overlap), 0]),
            ]]
        case let .equirectangular(bounds):
            kind = .equirectangular
            textureTrackIDs = [nil]
            constants = [[.vector([bounds.top, bounds.bottom, bounds.left, bounds.right])]]
        }
        let unmount = fixed.motionMount.transposed
        lensFromCamera = fixed.viewToInputs.map { $0 * unmount }
        sourceAngularDensity = Self.sourceAngularDensity(of: layout, regions: fixed.regions)
    }

    /// The output arguments: a vector of width, height, −1 for an
    /// equirectangular output (a viewport's ξ, 0 … 1, otherwise) and the
    /// viewport's half width, then the viewport's sphericity (1, unread, for
    /// an equirectangular output) — `ViewportProjection`.
    static func outputArguments(_ projection: SphericalOutputProjection, width: Int, height: Int) -> [KernelArgument] {
        guard let viewport = projection.viewportProjection else {
            return [.vector([Double(width), Double(height), -1, 0]), .scalar(1)]
        }
        return [.vector([Double(width), Double(height), viewport.xi, viewport.halfWidth]), .scalar(viewport.sphericity)]
    }

    /// The rotation from the output's own frame to each lens (or camera)
    /// frame: the layout's rotation times the view's (identity for a whole
    /// sphere, which has no "where it looks"). With a `motion` correction,
    /// the layout's mount gives way to the correction's rotation at `seconds`
    /// (stabilization, horizon lock), and a GoPro's `.gravity` levels by its
    /// gravity at `seconds`; without one, every frame turns
    /// by the layout's own rotation (a GoPro's levelled by its start gravity).
    func rotations(
        for projection: SphericalOutputProjection, at seconds: Double = 0, motion: SphericalMotionCorrection? = nil
    ) -> [Mat3] {
        let view: Mat3 = switch projection {
        case let .viewport(view, _): view.normalized.rotation
        case .equirectangular: .identity
        }
        if kind == .eac, let camera = motion?.gravityViewToCamera(at: seconds) { return [camera * view] }
        if let motion {
            let camera = motion.cameraFromView(at: seconds, geometry: geometry) * view
            return lensFromCamera.map { $0 * camera }
        }
        return layoutRotations.map { $0 * view }
    }

    /// The kernel's arguments after its samplers, in the order of its
    /// signature.
    func arguments(
        _ projection: SphericalOutputProjection, width: Int, height: Int, at seconds: Double = 0,
        motion: SphericalMotionCorrection? = nil
    ) -> [KernelArgument] {
        let output = Self.outputArguments(projection, width: width, height: height)
        let rows: [[KernelArgument]] = rotations(for: projection, at: seconds, motion: motion).map { m in
            (0..<3).map { r in
                let row = m.row(r)
                return .vector([row.x, row.y, row.z])
            }
        }
        switch kind {
        case .fisheye:
            // output (two), shared, then per lens: three rows, then its five vectors
            return output + constants[0] + rows[0] + constants[1] + rows[1] + constants[2]
        case .eac, .equirectangular:
            return output + rows[0] + constants[0]
        }
    }
}
