//
//  SphericalPreviewBufferTests.swift
//  Trimly360KitTests
//
//  The preview keeps copies of its own, not the decoder's buffers: a decoder has
//  few of them and stops when none comes back.
//

import CoreImage
import CoreVideo
import Foundation
import Testing
@testable import Trimly360Kit

@Suite("Spherical preview buffer ownership")
struct SphericalPreviewBufferTests {
    private func recipe() -> SphericalFrameRecipe {
        SphericalFrameRecipe(
            parameters: SphericalKernelParameters(layout: .equirectangular(.full)),
            viewportTangentScale: 1,
            configuration: .sdr(context: CIContext())
        )
    }

    private func attributes(_ format: OSType) -> [String: Any] {
        [kCVPixelBufferPixelFormatTypeKey as String: format,
         kCVPixelBufferWidthKey as String: 64, kCVPixelBufferHeightKey as String: 32,
         kCVPixelBufferIOSurfacePropertiesKey as String: [String: Int]()]
    }

    @Test("look-ahead releases decoder pool buffers before the display consumes any frame")
    func decoderPoolDoesNotRunDry() throws {
        var made: CVPixelBufferPool?
        try #require(CVPixelBufferPoolCreate(nil, nil, attributes(kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange) as CFDictionary, &made) == kCVReturnSuccess)
        let pool = try #require(made)
        let frames = SphericalPreviewFrames(now: { 0 }) // no surface refreshes here
        let surface = NSObject()
        frames.attachDisplay(owner: surface, onActivity: {})
        let recipe = recipe()
        let threshold = [kCVPixelBufferPoolAllocationThresholdKey as String: 2] as CFDictionary

        // A small decoder pool, a longer preroll. Keeping its source buffers
        // prevents it from producing the frames needed to start playback.
        for index in 0..<12 {
            try autoreleasepool {
                var source: CVPixelBuffer?
                let status = CVPixelBufferPoolCreatePixelBufferWithAuxAttributes(nil, pool, threshold, &source)
                try #require(status == kCVReturnSuccess, "decoder pool exhausted at frame \(index): \(status)")
                let buffer = try #require(source)
                #expect(frames.put(.init(seconds: Double(index) / 30, lenses: [buffer], recipe: recipe)))
            }
        }
        #expect(frames.take(at: 0, rate: 1) != nil)
        #expect(frames.take(at: 11.0 / 30, rate: 1) != nil)
    }

    @Test("queued lenses own their pixels and preserve format, color tags, missing lenses and aliases", arguments: [
        kCVPixelFormatType_32BGRA, kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange,
        kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange, kCVPixelFormatType_64RGBAHalf,
    ])
    func queuedPixelsAreIndependent(format: OSType) throws {
        var made: CVPixelBuffer?
        try #require(CVPixelBufferCreate(nil, 64, 32, format, attributes(format) as CFDictionary, &made) == kCVReturnSuccess)
        let source = try #require(made)
        fill(source, with: 73)
        CVBufferSetAttachment(source, kCVImageBufferColorPrimariesKey, kCVImageBufferColorPrimaries_ITU_R_2020, .shouldPropagate)
        let frames = SphericalPreviewFrames(now: { 0 }) // no surface refreshes here
        let surface = NSObject()
        frames.attachDisplay(owner: surface, onActivity: {})
        #expect(frames.put(.init(seconds: 0, lenses: [source, nil, source], recipe: recipe())))
        let saved = try #require(frames.take(at: 0, rate: 0)).frame
        let copy = try #require(saved.lenses[0])
        #expect(copy !== source, "the display must not retain the decoder's surface")
        #expect(saved.lenses[1] == nil)
        #expect(saved.lenses[2] === copy, "a side-by-side source is copied once")
        #expect(CVPixelBufferGetPixelFormatType(copy) == format)
        #expect(CVPixelBufferGetWidth(copy) == 64 && CVPixelBufferGetHeight(copy) == 32)
        #expect(CVBufferCopyAttachment(copy, kCVImageBufferColorPrimariesKey, nil) as? String == kCVImageBufferColorPrimaries_ITU_R_2020 as String)
        fill(source, with: 99)
        CVPixelBufferLockBaseAddress(copy, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(copy, .readOnly) }
        for plane in 0..<max(1, CVPixelBufferGetPlaneCount(copy)) {
            let base = CVPixelBufferIsPlanar(copy) ? CVPixelBufferGetBaseAddressOfPlane(copy, plane) : CVPixelBufferGetBaseAddress(copy)
            #expect(try #require(base).load(as: UInt8.self) == 73)
        }
    }

    private func fill(_ buffer: CVPixelBuffer, with byte: Int32) {
        CVPixelBufferLockBaseAddress(buffer, [])
        defer { CVPixelBufferUnlockBaseAddress(buffer, []) }
        if CVPixelBufferIsPlanar(buffer) {
            for plane in 0..<CVPixelBufferGetPlaneCount(buffer) {
                if let base = CVPixelBufferGetBaseAddressOfPlane(buffer, plane) {
                    memset(base, byte, CVPixelBufferGetBytesPerRowOfPlane(buffer, plane) * CVPixelBufferGetHeightOfPlane(buffer, plane))
                }
            }
        } else if let base = CVPixelBufferGetBaseAddress(buffer) {
            memset(base, byte, CVPixelBufferGetBytesPerRow(buffer) * CVPixelBufferGetHeight(buffer))
        }
    }
}
