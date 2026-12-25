//
//  RenderSupport.swift
//  Trimly360KitTests
//
//  What the rendering tests share: whether this machine can stitch at all, and a
//  colour configuration for synthetic frames.
//

import AVFoundation
import CoreImage
import Foundation
import Metal
import Testing
@testable import Trimly360Kit

nonisolated enum RenderSupport {
    /// Whether the GPU of this machine runs the stitch kernels and gives pixels
    /// back. A hosted runner may have no Metal device, one that takes the work
    /// and draws nothing, or a virtual one that draws a small picture and stops
    /// answering under the rendering tests; the last has no dynamic libraries.
    /// `TRIMLY360KIT_TESTS_WITHOUT_GPU=1` answers for such a machine, to see what
    /// still runs there.
    static let canStitch: Bool = {
        guard ProcessInfo.processInfo.environment["TRIMLY360KIT_TESTS_WITHOUT_GPU"] != "1",
              MTLCreateSystemDefaultDevice()?.supportsDynamicLibraries == true, SphericalKernel.isAvailable,
              let stitched = try? SphericalKernel.stitch(
                  [CIImage(color: .white).cropped(to: CGRect(x: 0, y: 0, width: 8, height: 4))],
                  parameters: SphericalKernelParameters(layout: .equirectangular(.full)),
                  projection: .equirectangular, width: 8, height: 4
              ) else { return false }
        var bytes = [UInt8](repeating: 0, count: 8 * 4 * 4)
        CIContext(options: [.workingColorSpace: NSNull(), .outputColorSpace: NSNull()]).render(
            stitched, toBitmap: &bytes, rowBytes: 8 * 4,
            bounds: CGRect(x: 0, y: 0, width: 8, height: 4), format: .RGBA8, colorSpace: nil
        )
        return bytes.allSatisfy { $0 > 250 }
    }()
}

nonisolated extension Trait where Self == ConditionTrait {
    /// For a test or a suite that renders with the stitch kernels.
    static var stitchesOnGPU: Self {
        .enabled(if: RenderSupport.canStitch, "This machine has no GPU that runs the stitch kernels.")
    }
}

nonisolated extension SphericalRenderConfiguration {
    /// An 8-bit output tagged Rec. 709, rendered with `context`.
    static func sdr(context: CIContext = CIContext()) -> SphericalRenderConfiguration {
        SphericalRenderConfiguration(
            colorProperties: [
                AVVideoColorPrimariesKey: AVVideoColorPrimaries_ITU_R_709_2,
                AVVideoTransferFunctionKey: AVVideoTransferFunction_ITU_R_709_2,
                AVVideoYCbCrMatrixKey: AVVideoYCbCrMatrix_ITU_R_709_2,
            ],
            isHDR: false, rendersHalfFloat: false,
            outputColorSpace: CGColorSpace(name: CGColorSpace.coreMedia709)!, context: context
        )
    }
}
