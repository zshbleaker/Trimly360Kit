//
//  SphericalPreviewBufferCopy.swift
//  Trimly360Kit
//
//  A deferred preview must not hold the decoder's pool surfaces until display:
//  its preroll can need more surfaces than the decoder can allocate. Keep native
//  pixel copies instead. No color conversion, including for 10-bit YUV / HDR.
//
//  The copy is a GPU blit between the IOSurfaces, plane by plane, bits as they
//  are (an unsigned-integer texture of each plane's element size), committed
//  and not waited for: two 3840² 10-bit lens frames a frame are up to 4.4 GB/s
//  at 8K50. The decoder's buffers are held until the GPU has read them, and
//  whoever reads the copy waits for it first (`Copy.waitUntilCopied`) — by
//  display time, frames of look-ahead later, it has long finished. One copy is in
//  flight at a time: the next waits for the one before, so a preroll burst pins
//  at most one more of the decoder's surfaces, and only for as long as the GPU
//  takes, than a CPU copy would. A buffer that is not an IOSurface, a plane
//  element Metal has no format for, or no GPU falls back to the CPU copy, done
//  when `copy` returns.
//
//  Measured on an M4 Pro, two 3840² x420 lenses a frame: `memcpy` takes 1.5 ms of
//  the compositor thread's CPU a frame; the blit 0.1 ms, the GPU done ~3 ms after
//  the commit. Waiting for the blit on the compositor thread would cost it 3.2 ms
//  a frame.
//
import CoreVideo
import Foundation
import IOSurface
import Metal

// Safety: `pools` and `inFlight` (a `CVPixelBufferPool` and an `MTLCommandBuffer`,
// neither Sendable) are read and written only while `lock` is held; `blitter` is
// an immutable `let`.
nonisolated final class SphericalPreviewBufferCopy: @unchecked Sendable {
    /// Lens copies, and the GPU work that may still be filling them.
    ///
    /// Safety: `CVPixelBuffer` and `MTLCommandBuffer` are not Sendable. A `Copy`
    /// is immutable; its buffers are written once by the copy before it is
    /// returned (CPU) or by the GPU command, which `waitUntilCopied` fences.
    nonisolated struct Copy: @unchecked Sendable {
        let lenses: [CVPixelBuffer?]
        fileprivate let command: MTLCommandBuffer?

        /// Blocks until the pixels are in `lenses`; at once for a CPU copy or
        /// a finished blit. False when the GPU failed: the pixels are not there.
        @discardableResult
        func waitUntilCopied() -> Bool {
            guard let command else { return true }
            command.waitUntilCompleted()
            return command.status == .completed
        }
    }

    private struct Key: Hashable {
        let width: Int
        let height: Int
        let format: OSType
    }

    private let lock = NSLock()
    private var pools: [Key: CVPixelBufferPool] = [:]
    private let blitter: Blitter?
    /// The last GPU copy committed, which the next one waits for.
    private var inFlight: MTLCommandBuffer?

    /// `usesGPU: false` copies on the CPU only (the measurement's baseline).
    init(usesGPU: Bool = true) {
        blitter = usesGPU ? Blitter.shared : nil
    }

    /// A copy of each lens (a lens passed twice copied once), or nil when a
    /// buffer cannot be had or copied.
    func copy(_ lenses: [CVPixelBuffer?]) -> Copy? {
        let previous = locked { inFlight }
        previous?.waitUntilCompleted()
        var originals: [CVPixelBuffer] = []
        var copies: [CVPixelBuffer] = []
        var result: [CVPixelBuffer?] = []
        for lens in lenses {
            guard let lens else { result.append(nil); continue }
            if let index = originals.firstIndex(where: { $0 === lens }) {
                result.append(copies[index])
                continue
            }
            guard let copy = buffer(for: lens) else { return nil }
            originals.append(lens)
            copies.append(copy)
            result.append(copy)
        }
        let command = blitter?.copy(originals, to: copies)
        if let command { locked { inFlight = command } }
        if command == nil {
            for (source, output) in zip(originals, copies) where !Self.cpuCopy(source, to: output) { return nil }
        }
        for (source, output) in zip(originals, copies) {
            // A recycled destination may still carry the previous frame's tags.
            CVBufferRemoveAllAttachments(output)
            CVBufferPropagateAttachments(source, output)
        }
        return Copy(lenses: result, command: command)
    }

    func reset() {
        locked { pools.removeAll() }
    }

    private func locked<T>(_ body: () -> T) -> T {
        lock.lock()
        defer { lock.unlock() }
        return body()
    }

    private func buffer(for source: CVPixelBuffer) -> CVPixelBuffer? {
        lock.lock()
        defer { lock.unlock() }
        let key = Key(width: CVPixelBufferGetWidth(source), height: CVPixelBufferGetHeight(source),
                      format: CVPixelBufferGetPixelFormatType(source))
        if pools[key] == nil {
            let attributes: [String: Any] = [
                kCVPixelBufferWidthKey as String: key.width,
                kCVPixelBufferHeightKey as String: key.height,
                kCVPixelBufferPixelFormatTypeKey as String: key.format,
                kCVPixelBufferMetalCompatibilityKey as String: true,
                kCVPixelBufferIOSurfacePropertiesKey as String: [String: Int](),
            ]
            var pool: CVPixelBufferPool?
            guard CVPixelBufferPoolCreate(nil, nil, attributes as CFDictionary, &pool) == kCVReturnSuccess,
                  let pool else { return nil }
            // Two lens shapes normally suffice. Retire old configurations
            // across file changes without retaining their free surfaces.
            if pools.count >= 2 { pools.removeAll() }
            pools[key] = pool
        }
        guard let pool = pools[key] else { return nil }
        var buffer: CVPixelBuffer?
        guard CVPixelBufferPoolCreatePixelBuffer(nil, pool, &buffer) == kCVReturnSuccess else { return nil }
        return buffer
    }

    private static func cpuCopy(_ source: CVPixelBuffer, to output: CVPixelBuffer) -> Bool {
        guard CVPixelBufferLockBaseAddress(source, .readOnly) == kCVReturnSuccess else { return false }
        defer { CVPixelBufferUnlockBaseAddress(source, .readOnly) }
        guard CVPixelBufferLockBaseAddress(output, []) == kCVReturnSuccess else { return false }
        defer { CVPixelBufferUnlockBaseAddress(output, []) }
        let planar = CVPixelBufferIsPlanar(source)
        for plane in 0..<max(1, CVPixelBufferGetPlaneCount(source)) {
            let src = planar ? CVPixelBufferGetBaseAddressOfPlane(source, plane) : CVPixelBufferGetBaseAddress(source)
            let dst = planar ? CVPixelBufferGetBaseAddressOfPlane(output, plane) : CVPixelBufferGetBaseAddress(output)
            guard let src, let dst else { return false }
            let srcStride = planar ? CVPixelBufferGetBytesPerRowOfPlane(source, plane) : CVPixelBufferGetBytesPerRow(source)
            let dstStride = planar ? CVPixelBufferGetBytesPerRowOfPlane(output, plane) : CVPixelBufferGetBytesPerRow(output)
            let height = planar ? CVPixelBufferGetHeightOfPlane(source, plane) : CVPixelBufferGetHeight(source)
            if srcStride == dstStride {
                memcpy(dst, src, srcStride * height)
            } else {
                for row in 0..<height {
                    memcpy(dst.advanced(by: row * dstStride), src.advanced(by: row * srcStride), min(srcStride, dstStride))
                }
            }
        }
        return true
    }
}

/// Copies IOSurface-backed pixel buffers into others of the same shapes on
/// the GPU, in one command buffer it commits and does not wait for.
private nonisolated final class Blitter: Sendable {
    static let shared = Blitter()

    private let device: MTLDevice
    private let queue: MTLCommandQueue
    private let storageMode: MTLStorageMode

    private init?() {
        guard let device = MTLCreateSystemDefaultDevice(), let queue = device.makeCommandQueue() else { return nil }
        self.device = device
        self.queue = queue
        queue.label = "Trimly360Kit preview lens copy"
        #if os(macOS)
        storageMode = device.hasUnifiedMemory ? .shared : .managed
        #else
        storageMode = .shared
        #endif
    }

    /// The committed copy of each source into its output, or nil — nothing
    /// encoded — when one of them cannot be blitted.
    func copy(_ sources: [CVPixelBuffer], to outputs: [CVPixelBuffer]) -> MTLCommandBuffer? {
        var pairs: [(MTLTexture, MTLTexture)] = []
        for (source, output) in zip(sources, outputs) {
            guard let from = CVPixelBufferGetIOSurface(source)?.takeUnretainedValue(),
                  let to = CVPixelBufferGetIOSurface(output)?.takeUnretainedValue() else { return nil }
            let planeCount = IOSurfaceGetPlaneCount(from)
            guard planeCount == IOSurfaceGetPlaneCount(to) else { return nil }
            for plane in 0..<max(1, planeCount) {
                guard let pair = textures(from, to, plane: plane, planar: planeCount > 0) else { return nil }
                pairs.append(pair)
            }
        }
        guard !pairs.isEmpty, let command = queue.makeCommandBuffer(),
              let encoder = command.makeBlitCommandEncoder() else { return nil }
        for (source, destination) in pairs {
            encoder.copy(from: source, to: destination)
            #if os(macOS)
            // A discrete GPU's copy of a managed texture reaches the IOSurface
            // a CPU reader locks only once synchronized.
            if storageMode == .managed { encoder.synchronize(resource: destination) }
            #endif
        }
        encoder.endEncoding()
        // The decoder's buffers stay out of its pool until the GPU has read
        // them; the compositor finishes its request long before. Let go of
        // them there, not with the handler, which the command may keep.
        let held = HeldBuffers(sources)
        command.addCompletedHandler { finished in
            held.release()
            if finished.status != .completed {
                SphericalLog.write(.error, category: .media, "preview.copy.gpuFailed \(finished.error?.localizedDescription ?? "")")
            }
        }
        command.commit()
        return command
    }

    /// The plane of each surface as a texture of unsigned integers its
    /// element's size, so the copy moves bits and never converts them.
    private func textures(_ from: IOSurfaceRef, _ to: IOSurfaceRef, plane: Int, planar: Bool) -> (MTLTexture, MTLTexture)? {
        let width = planar ? IOSurfaceGetWidthOfPlane(from, plane) : IOSurfaceGetWidth(from)
        let height = planar ? IOSurfaceGetHeightOfPlane(from, plane) : IOSurfaceGetHeight(from)
        let bytes = planar ? IOSurfaceGetBytesPerElementOfPlane(from, plane) : IOSurfaceGetBytesPerElement(from)
        let elementWidth = planar ? IOSurfaceGetElementWidthOfPlane(from, plane) : IOSurfaceGetElementWidth(from)
        let elementHeight = planar ? IOSurfaceGetElementHeightOfPlane(from, plane) : IOSurfaceGetElementHeight(from)
        guard elementWidth > 0, elementHeight > 0, let format = Self.format(bytesPerElement: bytes) else { return nil }
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: format,
            width: (width + elementWidth - 1) / elementWidth,
            height: (height + elementHeight - 1) / elementHeight,
            mipmapped: false
        )
        descriptor.usage = .shaderRead
        descriptor.storageMode = storageMode
        guard descriptor.width > 0, descriptor.height > 0,
              let source = device.makeTexture(descriptor: descriptor, iosurface: from, plane: plane),
              let destination = device.makeTexture(descriptor: descriptor, iosurface: to, plane: plane)
        else { return nil }
        return (source, destination)
    }

    private static func format(bytesPerElement: Int) -> MTLPixelFormat? {
        switch bytesPerElement {
        case 1: .r8Uint
        case 2: .r16Uint
        case 4: .r32Uint
        case 8: .rg32Uint
        case 16: .rgba32Uint
        default: nil
        }
    }
}

/// Buffers kept alive until `release`, from whichever thread calls it once.
///
/// Safety: `CVPixelBuffer` is not Sendable, but the box only retains the buffers
/// and drops them in `release`, which the GPU completion handler calls once;
/// nothing reads them through the box, and construction precedes that hand-off.
private nonisolated final class HeldBuffers: @unchecked Sendable {
    private var buffers: [CVPixelBuffer]?

    init(_ buffers: [CVPixelBuffer]) {
        self.buffers = buffers
    }

    func release() {
        buffers = nil
    }
}
