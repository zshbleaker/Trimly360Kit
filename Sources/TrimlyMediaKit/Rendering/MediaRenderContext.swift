//
//  MediaRenderContext.swift
//  TrimlyMediaKit
//
//  One `CIContext` per configuration, shared process-wide.
//
//  Contexts are immutable and thread-safe but expensive to build, as each holds
//  its own Metal resources and caches. The configurations in use are few (the
//  working space is fixed; outputs are sRGB, HLG, PQ and whatever spaces an app
//  adds), so the table stays small and nothing is ever dropped from it.
//

import CoreGraphics
import CoreImage
import Foundation
import Synchronization

/// The Core Image contexts this library renders with, for an app's own renders
/// to share. Each configuration is built once and kept as long as the process
/// lives.
public nonisolated enum MediaRenderContext {
    /// Extended linear sRGB, the working space of every grade.
    ///
    /// HDR needs the headroom (an HLG peak decodes to about 5, a PQ peak to
    /// about 49), a wide gamut must not clip to sRGB primaries on its way
    /// through, and filters must blend light: scaling black next to white gives
    /// linear 0.5, where averaging the codes would give linear 0.21.
    public static let linearWorkingSpace = CGColorSpace(name: CGColorSpace.extendedLinearSRGB)
        ?? CGColorSpaceCreateDeviceRGB()

    /// The shared context of any other configuration.
    ///
    /// It does not cache intermediates, as a process-lifetime context would
    /// only hold their memory. A colour space without a name cannot be told
    /// apart from another, so with one the context is new on every call.
    ///
    /// - Parameters:
    ///   - working: the working colour space.
    ///   - format: the working pixel format.
    ///   - output: the output colour space.
    ///   - memoryTarget: the most memory one render may take, in megabytes
    ///     (`CIContextOption.memoryTarget`); `nil` for the platform's default.
    ///     A render whose inputs cannot be tiled fails above it, and the
    ///     default can be as low as 128 MB, on an Apple TV for example.
    public static func context(
        working: CGColorSpace = linearWorkingSpace,
        format: CIFormat = .RGBAh,
        output: CGColorSpace,
        memoryTarget: Int? = nil
    ) -> CIContext {
        guard let workingName = working.name as String?,
              let outputName = output.name as String? else {
            return make(working: working, format: format, output: output, memoryTarget: memoryTarget)
        }
        let key = Key(working: workingName, format: format.rawValue, output: outputName, memoryTarget: memoryTarget)
        return contexts.withLock { contexts in
            if let existing = contexts[key] { return existing }
            let context = make(working: working, format: format, output: output, memoryTarget: memoryTarget)
            contexts[key] = context
            return context
        }
    }

    private struct Key: Hashable {
        let working: String
        let format: Int32
        let output: String
        let memoryTarget: Int?
    }

    private static let contexts = Mutex<[Key: CIContext]>([:])

    private static func make(
        working: CGColorSpace, format: CIFormat, output: CGColorSpace, memoryTarget: Int?
    ) -> CIContext {
        var options: [CIContextOption: Any] = [
            .workingColorSpace: working,
            .workingFormat: format,
            .outputColorSpace: output,
            .cacheIntermediates: false,
        ]
        if let memoryTarget { options[.memoryTarget] = memoryTarget }
        return CIContext(options: options)
    }
}
