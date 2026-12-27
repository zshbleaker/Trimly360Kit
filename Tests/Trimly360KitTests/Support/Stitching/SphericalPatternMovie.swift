//
//  SphericalPatternMovie.swift
//  Trimly360KitTests
//
//  A real, decodable two-track movie whose lens frames are the pattern
//  textures of `PatternFrames` (H.264, one track per texture), for the
//  compositor tests: what comes out of the composition must be the pattern
//  seen through the view, as the CPU reference stitches it. Written to the
//  temporary directory; no real camera media.
//

import AVFoundation
import Foundation
@testable import Trimly360Kit

nonisolated enum SphericalPatternMovie {
    static func asset(at url: URL) -> AVURLAsset {
        AVURLAsset(url: url, options: [AVURLAssetPreferPreciseDurationAndTimingKey: true])
    }

    /// Writes `textures` as one video track each, `frameCounts[i]` frames at
    /// 30 fps, the last track disabled when `disableLastTrack` (as DJI
    /// disables its second lens). `laterTextures` changes the picture after
    /// frame zero to verify that thumbnails really read the first frame.
    /// `@concurrent`: filling the frames is a per-pixel loop that takes seconds
    /// in Debug, and a `@MainActor` suite calling it would hold the main actor
    /// for all of them — every other main-actor test, and any real-time
    /// AVPlayer test waiting on a main-thread refresh, stalls behind it.
    /// `colorProperties` labels the untagged frames (Rec. 709 by default); it
    /// does not convert them, so an HLG triple makes the codes HLG codes.
    /// `keyFrameInterval` 1 makes every frame a key frame; `nil` leaves it to
    /// the encoder, which writes one at the start of a movie this short.
    @concurrent
    static func write(
        _ textures: [RGBATexture],
        frameCounts: [Int]? = nil,
        disableLastTrack: Bool = false,
        laterTextures: [RGBATexture]? = nil,
        colorProperties: [String: String] = [
            AVVideoColorPrimariesKey: AVVideoColorPrimaries_ITU_R_709_2,
            AVVideoTransferFunctionKey: AVVideoTransferFunction_ITU_R_709_2,
            AVVideoYCbCrMatrixKey: AVVideoYCbCrMatrix_ITU_R_709_2,
        ],
        keyFrameInterval: Int? = nil,
        delayFrames: Int64 = 0,
        allowReordering: Bool? = nil,
        to url: URL
    ) async throws {
        let counts = frameCounts ?? Array(repeating: 3, count: textures.count)
        let writer = try AVAssetWriter(outputURL: url, fileType: .mov)
        var inputs: [AVAssetWriterInput] = []
        var adaptors: [AVAssetWriterInputPixelBufferAdaptor] = []
        for (index, texture) in textures.enumerated() {
            // A generous average bit rate (~3 bits a pixel at 30 fps), not
            // `AVVideoQualityKey`: only the hardware H.264 encoder takes
            // Quality, and with the hardware busy (parallel tests encoding)
            // the writer validates against the software encoder and RAISES an
            // Objective-C exception, which Swift cannot catch.
            var compression: [String: Any] = [AVVideoAverageBitRateKey: max(2_000_000, texture.width * texture.height * 90)]
            compression[AVVideoMaxKeyFrameIntervalKey] = keyFrameInterval
            compression[AVVideoAllowFrameReorderingKey] = allowReordering
            let settings: [String: Any] = [
                AVVideoCodecKey: AVVideoCodecType.h264,
                AVVideoWidthKey: texture.width, AVVideoHeightKey: texture.height,
                AVVideoCompressionPropertiesKey: compression,
                AVVideoColorPropertiesKey: colorProperties,
            ]
            // Settings the writer cannot take fail the test; constructing the input would raise
            guard writer.canApply(outputSettings: settings, forMediaType: .video) else {
                throw CocoaError(.fileWriteUnsupportedScheme)
            }
            let input = AVAssetWriterInput(mediaType: .video, outputSettings: settings)
            input.expectsMediaDataInRealTime = false
            if disableLastTrack, index == textures.count - 1 { input.marksOutputTrackAsEnabled = false }
            writer.add(input)
            inputs.append(input)
            adaptors.append(AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: [
                kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
                kCVPixelBufferWidthKey as String: texture.width, kCVPixelBufferHeightKey as String: texture.height,
            ]))
        }
        guard writer.startWriting() else { throw writer.error ?? CocoaError(.fileWriteUnknown) }
        writer.startSession(atSourceTime: .zero)
        for frame in 0..<(counts.max() ?? 0) {
            for index in inputs.indices where frame < counts[index] {
                while !inputs[index].isReadyForMoreMediaData {
                    if let error = writer.error { throw error }
                    try await Task.sleep(for: .milliseconds(2))
                }
                let texture = frame > 0 ? (laterTextures?[index] ?? textures[index]) : textures[index]
                let pixels = try pixelBuffer(texture, pool: adaptors[index].pixelBufferPool)
                guard adaptors[index].append(pixels, withPresentationTime: CMTime(value: Int64(frame) + delayFrames, timescale: 30)) else {
                    throw writer.error ?? CocoaError(.fileWriteUnknown)
                }
            }
        }
        for input in inputs { input.markAsFinished() }
        await writer.finishWriting()
        guard writer.status == .completed else { throw writer.error ?? CocoaError(.fileWriteUnknown) }
    }

    private static func pixelBuffer(_ texture: RGBATexture, pool: CVPixelBufferPool?) throws -> CVPixelBuffer {
        var buffer: CVPixelBuffer?
        if let pool {
            CVPixelBufferPoolCreatePixelBuffer(nil, pool, &buffer)
        } else {
            CVPixelBufferCreate(nil, texture.width, texture.height, kCVPixelFormatType_32BGRA, nil, &buffer)
        }
        guard let pixels = buffer else { throw CocoaError(.fileWriteUnknown) }
        CVPixelBufferLockBaseAddress(pixels, [])
        defer { CVPixelBufferUnlockBaseAddress(pixels, []) }
        guard let base = CVPixelBufferGetBaseAddress(pixels)?.assumingMemoryBound(to: UInt8.self) else {
            throw CocoaError(.fileWriteUnknown)
        }
        let rowBytes = CVPixelBufferGetBytesPerRow(pixels)
        for y in 0..<texture.height {
            for x in 0..<texture.width {
                let from = (y * texture.width + x) * 4
                let to = y * rowBytes + x * 4
                base[to] = texture.rgba[from + 2]
                base[to + 1] = texture.rgba[from + 1]
                base[to + 2] = texture.rgba[from]
                base[to + 3] = 255
            }
        }
        return pixels
    }

    /// Where the frames are read. A read waits for the compositor, and the tests run
    /// side by side: on the threads of Swift's cooperative pool, enough of them at once
    /// left none for the compositor, and all waited for ever.
    private static let reads = BlockingReads(width: 4)

    /// Moves a reader and its output to the thread that reads them.
    ///
    /// Safety: made by one task, handed over once and used by that one operation only.
    private struct Reading: @unchecked Sendable {
        let reader: AVAssetReader
        let output: AVAssetReaderVideoCompositionOutput
    }

    /// The RGBA pixels of every frame `composition` renders from `asset`
    /// (BGRA swapped to RGBA), in order.
    static func readFrames(_ asset: AVAsset, composition: AVVideoComposition) async throws -> [[UInt8]] {
        let reader = try AVAssetReader(asset: asset)
        let tracks = try await asset.loadTracks(withMediaType: .video)
        let output = AVAssetReaderVideoCompositionOutput(videoTracks: tracks, videoSettings: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
        ])
        output.videoComposition = composition
        reader.add(output)
        let reading = Reading(reader: reader, output: output)
        return try await reads.run {
            guard reading.reader.startReading() else { throw reading.reader.error ?? CocoaError(.fileReadUnknown) }
            var frames: [[UInt8]] = []
            while let sample = reading.output.copyNextSampleBuffer() {
                guard let pixels = CMSampleBufferGetImageBuffer(sample) else { continue }
                frames.append(rgba(pixels))
            }
            if reading.reader.status == .failed { throw reading.reader.error ?? CocoaError(.fileReadUnknown) }
            return frames
        }
    }

    static func rgba(_ pixels: CVPixelBuffer) -> [UInt8] {
        CVPixelBufferLockBaseAddress(pixels, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(pixels, .readOnly) }
        let width = CVPixelBufferGetWidth(pixels)
        let height = CVPixelBufferGetHeight(pixels)
        let rowBytes = CVPixelBufferGetBytesPerRow(pixels)
        guard let base = CVPixelBufferGetBaseAddress(pixels)?.assumingMemoryBound(to: UInt8.self) else { return [] }
        var out = [UInt8](repeating: 0, count: width * height * 4)
        for y in 0..<height {
            for x in 0..<width {
                let from = y * rowBytes + x * 4
                let to = (y * width + x) * 4
                out[to] = base[from + 2]
                out[to + 1] = base[from + 1]
                out[to + 2] = base[from]
                out[to + 3] = base[from + 3]
            }
        }
        return out
    }
}
