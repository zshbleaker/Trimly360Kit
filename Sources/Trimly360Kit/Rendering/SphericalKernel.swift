//
//  SphericalKernel.swift
//  Trimly360Kit
//
//  The GPU stitch: three Core Image kernels written in Metal and compiled at
//  run time (`CIKernel.kernels(withMetalString:)`, so that whoever compiles the
//  package needs no `.ci.metal` build flags), one per layout kind, each compiled
//  as a library of its own (see `compiled` for why). Each is a transcription of
//  the Swift that `SphericalSampler` runs, and the tests compare the two pixel for
//  pixel (`SphericalKernelTests`):
//
//  - `sphericalFisheye` ← `LensProjection.{mei,equidistant,kannalaBrandt}`,
//    `FisheyePairSampler.lensSamples`, `LensBlend`: ported from raw360-formats
//    `dual_fisheye_math.dart` and `raw_sampler.dart` (MIT);
//  - `sphericalEAC` ← `GoProEACGeometry.samples`: the face table and formulas of
//    max2-reframe-resolve `proto/eac.py` (MIT, Copyright (c) 2026 Sean
//    McConnachie) through raw360-formats `gopro_eac.dart` (MIT);
//  - `sphericalEquirect` ← `EquirectangularSampler.samples`: raw360-formats.
//
//  See THIRD_PARTY_NOTICES.md. Change a formula on one side, change it on the
//  other. Which value goes in which argument is `SphericalKernelParameters`'s
//  business, not this file's.
//
//  Conventions (`SphericalMath`): pixels are continuous from the top-left
//  corner with centres at half pixels; Core Image's are from the bottom-left,
//  so the kernels flip y on the way in (`dest.coord()`) and on the way out
//  (`sampleTop`). The kernels sample in the context's working space and do no
//  colour conversion of their own.
//

import CoreImage
import Foundation

nonisolated enum SphericalKernelError: Error, CustomStringConvertible {
    case compilation(String)
    case missingKernel(String)
    case textureCount(expected: Int, got: Int)
    case applyFailed

    var description: String {
        switch self {
        case let .compilation(message): "spherical kernel did not compile: \(message)"
        case let .missingKernel(name): "spherical kernel \(name) missing from the compiled library"
        case let .textureCount(expected, got): "spherical kernel needs \(expected) textures, got \(got)"
        case .applyFailed: "spherical kernel apply returned nil"
        }
    }
}

nonisolated enum SphericalKernel {
    /// The three kernels, compiled once per process on first use, **each from
    /// its own source string** (`source(for:)`), never as one library.
    /// Measured on macOS 27.2 (`SphericalSharedContextTests`): with the three
    /// compiled together by one `kernels(withMetalString:)` call, a `CIContext`
    /// that has rendered one of the two two-texture kernels draws the other
    /// pure black — EAC then fisheye and fisheye then EAC, at real and tiny
    /// texture sizes, with or without colour management — while the kernel it
    /// rendered first keeps rendering right. Compiled one per library they
    /// render right in any order, so compositions can share a context.
    /// Compiling needs a Metal device with dynamic library support; where
    /// there is none the error says so.
    private static let compiled: Result<[String: CIKernel], SphericalKernelError> = {
        var compiled: [String: CIKernel] = [:]
        for kind in SphericalKernelKind.allCases {
            do {
                guard let kernel = try CIKernel.kernels(withMetalString: source(for: kind))
                    .first(where: { $0.name == kind.functionName })
                else { return .failure(.missingKernel(kind.functionName)) }
                compiled[kind.functionName] = kernel
            } catch {
                return .failure(.compilation(error.localizedDescription))
            }
        }
        return .success(compiled)
    }()

    /// The compiled kernel of `kind`.
    static func kernel(_ kind: SphericalKernelKind) throws -> CIKernel {
        let kernels = try compiled.get()
        guard let kernel = kernels[kind.functionName] else { throw SphericalKernelError.missingKernel(kind.functionName) }
        return kernel
    }

    /// Whether the kernels compile on this device. Cheap after the first call.
    static var isAvailable: Bool {
        if case .success = compiled { return true }
        return false
    }

    /// A `width` × `height` picture of the sphere through `projection`,
    /// stitched from `textures` — one image per entry of
    /// `parameters.textureTrackIDs`, in that order (the same image twice for a
    /// side-by-side frame). Each texture must have its origin at (0, 0), as
    /// a `CIImage` of a pixel buffer has. `seconds` is source composition
    /// time, so GoPro gravity follows the same frame during playback/export.
    static func stitch(
        _ textures: [CIImage],
        parameters: SphericalKernelParameters,
        projection: SphericalOutputProjection,
        width: Int,
        height: Int,
        at seconds: Double = 0,
        motion: SphericalMotionCorrection? = nil
    ) throws -> CIImage {
        let expected = parameters.textureTrackIDs.count
        guard textures.count == expected else {
            throw SphericalKernelError.textureCount(expected: expected, got: textures.count)
        }
        let kernel = try kernel(parameters.kind)
        let values = parameters.arguments(projection, width: width, height: height, at: seconds, motion: motion).map(ciArgument)
        let extents = textures.map(\.extent)
        let output = CGRect(x: 0, y: 0, width: width, height: height)
        // Every output pixel can look anywhere on the sphere: each texture's
        // region of interest is all of it.
        guard let image = kernel.apply(
            extent: output,
            roiCallback: { index, _ in extents[Int(index)] },
            arguments: textures + values
        ) else { throw SphericalKernelError.applyFailed }
        return image
    }

    private static func ciArgument(_ argument: KernelArgument) -> Any {
        switch argument {
        case let .scalar(value):
            return NSNumber(value: value)
        case let .vector(values):
            let floats = values.map { CGFloat($0) }
            return floats.withUnsafeBufferPointer { CIVector(values: $0.baseAddress!, count: $0.count) }
        }
    }

    // MARK: - Metal source

    /// The whole Metal source of `kind`'s kernel: the shared helpers, then
    /// that kernel alone. One library per kernel (see `compiled`).
    static func source(for kind: SphericalKernelKind) -> String {
        switch kind {
        case .fisheye: prelude + lensSource + fisheyeSource
        case .eac: prelude + eacSource
        case .equirectangular: prelude + equirectSource
        }
    }

    static let prelude = """
    #include <metal_stdlib>
    #include <CoreImage/CoreImage.h>
    using namespace metal;

    // SphericalMath / ViewportProjection: the direction of an output pixel
    // (`o` = width, height, −1 for a whole sphere or a viewport's ξ, the
    // viewport's half width; `shape` = the viewport's sphericity). ξ = 0 is a
    // pinhole; past it shape 0 keeps uprights straight (Pannini) and shape 1
    // is the same all round, stereographic at ξ = 1.
    float3 sphericalOutputDirection(float2 c, float4 o, float shape) {
        float x = c.x;
        float y = o.y - c.y;
        if (o.z < -0.5f) {
            float lon = (x / o.x * 2.0f - 1.0f) * M_PI_F;
            float lat = M_PI_2_F - y / o.y * M_PI_F;
            return float3(cos(lat) * sin(lon), -sin(lat), cos(lat) * cos(lon));
        }
        float px = (2.0f * x / o.x - 1.0f) * o.w;
        float py = (2.0f * y / o.y - 1.0f) * o.w * o.y / o.x;
        float xi = o.z;
        float r2 = px * px + shape * py * py;
        float f = (xi + sqrt(1.0f + (1.0f - xi * xi) * r2)) / (r2 + 1.0f);
        return normalize(float3(f * px, f * py, f - xi));
    }

    // A texture read at continuous top-left pixel `p`, bilinear.
    float4 sphericalSampleTop(coreimage::sampler s, float2 p) {
        float2 size = s.size();
        return s.sample(s.transform(float2(p.x, size.y - p.y)));
    }

    float sphericalWithin(float value, float low, float high) {
        return low > high ? (low + high) * 0.5f : clamp(value, low, high);
    }

    """

    static let lensSource = """
    // FisheyePairSampler.lensSamples for one lens: (x, y) in the texture's
    // top-left pixels, the raw blend weight (< 0 when the lens does not see
    // the direction) and the angle off its axis in degrees.
    // shared: model (0 Mei, 1 equidistant, 2 Kannala-Brandt), maxTheta, blendStart, blendEnd
    // a: cx cy fx(radius) fy / b: xi k1 k2 k3 / c: k4 k5 p1 p2
    // rect: the frame rect of the lens on the canvas / region: its part of the texture
    float4 sphericalLens(float3 d, float4 shared, float4 a, float4 b, float4 c, float4 rect, float4 region, float2 size) {
        d = normalize(d);
        float thetaDeg = acos(clamp(d.z, -1.0f, 1.0f)) * 180.0f / M_PI_F;
        float4 miss = float4(0.0f, 0.0f, -1.0f, thetaDeg);
        if (thetaDeg >= shared.y) return miss;
        int model = int(shared.x + 0.5f);
        float planar = length(d.xy);
        float2 canvas;
        if (model == 0) {
            float depth = d.z + b.x;
            if (a.z == 0.0f || a.w == 0.0f || depth <= 1e-6f) return miss;
            float mx = d.x / depth;
            float my = d.y / depth;
            float r2 = mx * mx + my * my;
            float radial = 1.0f + r2 * (b.y + r2 * (b.z + r2 * (b.w + r2 * (c.x + r2 * c.y))));
            float dx = radial * mx + 2.0f * c.z * mx * my + c.w * (r2 + 2.0f * mx * mx);
            float dy = radial * my + c.z * (r2 + 2.0f * my * my) + 2.0f * c.w * mx * my;
            canvas = float2(a.z * dx + a.x, a.w * dy + a.y);
        } else if (model == 1) {
            if (a.z == 0.0f) return miss;
            if (planar < 1e-12f) {
                canvas = a.xy;
            } else {
                float r = a.z * thetaDeg / 100.0f;
                canvas = a.xy + r * d.xy / planar;
            }
        } else {
            if (a.z == 0.0f || a.w == 0.0f) return miss;
            float theta = thetaDeg * M_PI_F / 180.0f;
            float t2 = theta * theta;
            float thetaD = theta * (1.0f + t2 * (b.y + t2 * (b.z + t2 * (b.w + t2 * (c.x + t2 * c.y)))));
            if (planar < 1e-12f) {
                canvas = a.xy;
            } else {
                canvas = float2(a.x + a.z * thetaD * d.x / planar, a.y + a.w * thetaD * d.y / planar);
            }
        }
        float lx = (canvas.x - rect.x) / rect.z;
        float ly = (canvas.y - rect.y) / rect.w;
        if (lx < 0.0f || lx >= 1.0f || ly < 0.0f || ly >= 1.0f) return miss;
        float left = region.x * size.x;
        float right = (region.x + region.z) * size.x;
        float top = region.y * size.y;
        float bottom = (region.y + region.w) * size.y;
        float x = sphericalWithin(left + lx * (right - left), left + 0.5f, right - 0.5f);
        float y = sphericalWithin(top + ly * (bottom - top), top + 0.5f, bottom - 0.5f);
        float weight = 1.0f - smoothstep(shared.z, shared.w, thetaDeg);
        return float4(x, y, weight, thetaDeg);
    }

    """

    static let fisheyeSource = """
    [[ stitchable ]] float4 sphericalFisheye(
        coreimage::sampler t0, coreimage::sampler t1,
        float4 o, float shape, float4 shared,
        float3 p0, float3 p1, float3 p2, float4 a0, float4 b0, float4 c0, float4 rect0, float4 region0,
        float3 q0, float3 q1, float3 q2, float4 a1, float4 b1, float4 c1, float4 rect1, float4 region1,
        coreimage::destination dest)
    {
        float3 v = sphericalOutputDirection(dest.coord(), o, shape);
        float4 s0 = sphericalLens(float3(dot(p0, v), dot(p1, v), dot(p2, v)), shared, a0, b0, c0, rect0, region0, t0.size());
        float4 s1 = sphericalLens(float3(dot(q0, v), dot(q1, v), dot(q2, v)), shared, a1, b1, c1, rect1, region1, t1.size());
        bool sees0 = s0.z >= 0.0f;
        bool sees1 = s1.z >= 0.0f;
        float total = (sees0 ? s0.z : 0.0f) + (sees1 ? s1.z : 0.0f);
        if (total > 0.0f) {
            float3 colour = float3(0.0f);
            if (sees0 && s0.z > 0.0f) colour += sphericalSampleTop(t0, s0.xy).rgb * (s0.z / total);
            if (sees1 && s1.z > 0.0f) colour += sphericalSampleTop(t1, s1.xy).rgb * (s1.z / total);
            return float4(colour, 1.0f);
        }
        // LensBlend.resolve: no weight anywhere, the lens closest to its axis alone
        if (sees0 && (!sees1 || s0.w <= s1.w)) return float4(sphericalSampleTop(t0, s0.xy).rgb, 1.0f);
        if (sees1) return float4(sphericalSampleTop(t1, s1.xy).rgb, 1.0f);
        return float4(0.0f, 0.0f, 0.0f, 1.0f);
    }

    """

    static let eacSource = """
    // GoProEACGeometry.samples. geo: face, half, middle, right / track: width, height, overlap.
    [[ stitchable ]] float4 sphericalEAC(
        coreimage::sampler t0, coreimage::sampler t1,
        float4 o, float shape, float3 r0, float3 r1, float3 r2, float4 geo, float4 track,
        coreimage::destination dest)
    {
        float3 v = sphericalOutputDirection(dest.coord(), o, shape);
        float3 c = float3(dot(r0, v), dot(r1, v), dot(r2, v));
        // The face table of GoProEACGeometry.faces, unrolled: what each face's
        // forward, column and row axes read of c, first face on a tie.
        int face = 0;
        float best = -c.x;
        if (c.z > best) { best = c.z; face = 1; }
        if (c.x > best) { best = c.x; face = 2; }
        if (-c.y > best) { best = -c.y; face = 3; }
        if (-c.z > best) { best = -c.z; face = 4; }
        if (c.y > best) { best = c.y; face = 5; }
        if (best <= 0.0f) return float4(0.0f, 0.0f, 0.0f, 1.0f);
        float alongColumns;
        switch (face) {
            case 0: alongColumns = c.z; break;
            case 1: alongColumns = c.x; break;
            case 2: alongColumns = -c.z; break;
            case 3: alongColumns = -c.z; break;
            case 4: alongColumns = c.y; break;
            default: alongColumns = c.z; break;
        }
        float alongRows = face < 3 ? -c.y : -c.x;
        float f = geo.x;
        float halfWidth = geo.y;
        float middle = geo.z;
        float right = geo.w;
        float overlap = track.z;
        float col = (atan(alongColumns / best) * 4.0f / M_PI_F + 1.0f) / 2.0f * f;
        float row = (atan(alongRows / best) * 4.0f / M_PI_F + 1.0f) / 2.0f * f;
        float y = clamp(row, 0.5f, f - 0.5f);
        int slot = face % 3;
        float xa;
        float xb;
        float wb = 0.0f;
        if (slot == 1) {
            xa = clamp(middle + col, middle + 0.5f, middle + f - 0.5f);
            xb = xa;
        } else {
            float base = slot == 0 ? 0.0f : right;
            wb = overlap > 0.0f ? clamp((col - 0.5f - (f - halfWidth)) / overlap, 0.0f, 1.0f) : (col >= halfWidth ? 1.0f : 0.0f);
            xa = clamp(base + col, base + 0.5f, base + halfWidth - 0.5f);
            xb = clamp(base + halfWidth + col - (f - halfWidth), base + halfWidth + 0.5f, base + 2.0f * halfWidth - 0.5f);
        }
        float3 ca;
        float3 cb;
        if (face < 3) {
            float2 scale = t0.size() / track.xy;
            ca = sphericalSampleTop(t0, float2(xa, y) * scale).rgb;
            cb = sphericalSampleTop(t0, float2(xb, y) * scale).rgb;
        } else {
            float2 scale = t1.size() / track.xy;
            ca = sphericalSampleTop(t1, float2(xa, y) * scale).rgb;
            cb = sphericalSampleTop(t1, float2(xb, y) * scale).rgb;
        }
        return float4(mix(ca, cb, wb), 1.0f);
    }

    """

    static let equirectSource = """
    // EquirectangularSampler.samples. bounds: top, bottom, left, right.
    [[ stitchable ]] float4 sphericalEquirect(
        coreimage::sampler t0, float4 o, float shape, float3 r0, float3 r1, float3 r2, float4 bounds,
        coreimage::destination dest)
    {
        float3 v = sphericalOutputDirection(dest.coord(), o, shape);
        float3 d = float3(dot(r0, v), dot(r1, v), dot(r2, v));
        float len = length(d);
        float lon = 0.0f;
        float lat = 0.0f;
        if (len > 0.0f) {
            lon = atan2(d.x, d.z);
            lat = asin(clamp(-d.y / len, -1.0f, 1.0f));
        }
        float u = (lon / M_PI_F + 1.0f) / 2.0f;
        float w = 0.5f - lat / M_PI_F;
        float width = 1.0f - bounds.z - bounds.w;
        float height = 1.0f - bounds.x - bounds.y;
        if (width <= 0.0f || height <= 0.0f) return float4(0.0f, 0.0f, 0.0f, 1.0f);
        float lu = (u - bounds.z) / width;
        float lv = (w - bounds.x) / height;
        // A full circle is closed: +180 degrees on the right edge is -180 on the left.
        bool wraps = bounds.z == 0.0f && bounds.w == 0.0f;
        if (lu < 0.0f || (wraps ? lu > 1.0f : lu >= 1.0f) || lv < 0.0f || lv >= 1.0f) return float4(0.0f, 0.0f, 0.0f, 1.0f);
        float2 size = t0.size();
        float y = clamp(lv * size.y, 0.5f, size.y - 0.5f);
        float x = lu * size.x;
        if (wraps && (x < 0.5f || x > size.x - 0.5f)) {
            // Between the last column and the first: blend the two, as EquirectangularSampler does.
            float towardFirst = x < 0.5f ? x + 0.5f : x - (size.x - 0.5f);
            float3 first = sphericalSampleTop(t0, float2(0.5f, y)).rgb;
            float3 last = sphericalSampleTop(t0, float2(size.x - 0.5f, y)).rgb;
            return float4(mix(last, first, towardFirst), 1.0f);
        }
        return float4(sphericalSampleTop(t0, float2(clamp(x, 0.5f, size.x - 0.5f), y)).rgb, 1.0f);
    }
    """
}
