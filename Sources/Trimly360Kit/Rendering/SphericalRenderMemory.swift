//
//  SphericalRenderMemory.swift
//  Trimly360Kit
//
//  How much memory one Core Image render of a stitch may use — the pure
//  decision behind the `memoryTarget` of a spherical composition's context.
//
//  Every output pixel of a stitch can look anywhere on the sphere, so each
//  lens texture's region of interest is all of it (`SphericalKernel.stitch`):
//  tiling the output does not shrink what a render needs, which is every
//  lens whole in the working format. Core Image refuses a render whose need
//  is above the context's memory limit ("memory requirement … too big"), and
//  `CIContext.render(_:to:CVPixelBuffer)` drops that error, leaving the
//  output buffer as it was. Measured on an Apple TV 4K (A12): the default
//  limit is 128 MB, an X5's two 3840² lenses need 225 MiB, and every frame of
//  the file comes out black. The Mac's default is far higher.
//
//  Pure logic: CoreGraphics sizes in, megabytes out.
//

import CoreGraphics

nonisolated enum SphericalRenderMemory {
    /// What a pixel of the context's working format (`.RGBAh`) takes.
    static let workingBytesPerPixel = 8
    /// The least target set: the Mac's own render load, so a small file's
    /// context is never held tighter than a default one would be on a Mac.
    static let floorMegabytes = 256
    /// Beyond the lenses: an output tile, the caller's step, Core Image's own.
    static let headroomMegabytes = 64
    /// Targets round up to this, so the files of one camera share a context.
    static let bucketMegabytes = 64

    /// The bytes the lens textures of one render take in the working format:
    /// one entry per distinct lens texture (a side-by-side frame is one).
    static func lensBytes(textureSizes: [CGSize]) -> Int {
        textureSizes.reduce(0) { total, size in
            let width = max(0, Int(size.width.rounded(.up)))
            let height = max(0, Int(size.height.rounded(.up)))
            return total + width * height * workingBytesPerPixel
        }
    }

    /// The `CIContextOption.memoryTarget` (in megabytes) a context rendering
    /// these lens textures needs: the lenses with a quarter more, plus the
    /// headroom, in whole buckets, never under the floor.
    static func memoryTargetMegabytes(textureSizes: [CGSize]) -> Int {
        let mebibyte = Double(1 << 20)
        let lenses = Double(lensBytes(textureSizes: textureSizes)) / mebibyte
        let needed = lenses * 1.25 + Double(headroomMegabytes)
        let buckets = (needed / Double(bucketMegabytes)).rounded(.up)
        return max(floorMegabytes, Int(buckets) * bucketMegabytes)
    }
}
