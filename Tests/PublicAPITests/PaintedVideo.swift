//
//  PaintedVideo.swift
//  PublicAPITests
//
//  Short videos with a picture for each kind of layout, and the colour each
//  direction of the sphere must then have: what `SphericalSampler` says is read
//  there, of what was painted. No picture of a camera is in them.
//

import TrimlyMediaKit
import AVFoundation
import CoreImage
import Foundation
import Metal
import Testing
import Trimly360Kit

/// Whether this machine can stitch. `TRIMLY360KIT_TESTS_WITHOUT_GPU=1` answers for
/// one that cannot.
nonisolated let canStitch = ProcessInfo.processInfo.environment["TRIMLY360KIT_TESTS_WITHOUT_GPU"] != "1"
    && MTLCreateSystemDefaultDevice()?.supportsDynamicLibraries == true

nonisolated struct PaintedVideo: Sendable, CustomTestStringConvertible {
    let testDescription: String
    /// The name and the tracks a camera would have given it.
    let pathExtension: String
    let tracks: [SphericalProbe.VideoTrack]
    /// The size each track is written in.
    let width: Int
    let height: Int

    static let fisheyes = PaintedVideo(
        testDescription: "two fisheye lenses", pathExtension: "insv",
        tracks: [.init(id: 1, width: 3840, height: 3840), .init(id: 2, width: 3840, height: 3840)], width: 384, height: 384
    )
    static let faces = PaintedVideo(
        testDescription: "GoPro faces", pathExtension: "360",
        tracks: [.init(id: 1, width: 4096, height: 1344), .init(id: 2, width: 4096, height: 1344)], width: 1024, height: 336
    )
    static let sphere = PaintedVideo(
        testDescription: "a stitched sphere", pathExtension: "mp4",
        tracks: [.init(id: 1, width: 3840, height: 1920)], width: 512, height: 256
    )

    /// What probing the file gives.
    func layout() throws -> SphericalLayout {
        let request = SphericalProbeRequest(
            pathExtension: pathExtension, videoTracks: tracks, declaredProjection: tracks.count == 1 ? .equirectangular : nil
        )
        return try #require(try request.inspect(reading: MediaDataSource(Data())).layout)
    }

    /// Red tells how far a place is from the sides, so that a sphere has no seam
    /// behind the viewer; green grows downwards, and blue tells the tracks apart.
    private func paint(x: Double, y: Double, track: Int) -> SIMD3<Double> {
        SIMD3(125 - 85 * cos(2 * .pi * x), 40 + 170 * y, track == 0 ? 60 : 190)
    }

    /// The colour in the middle of the picture when looking to `view`.
    func colour(at view: SphericalView, layout: SphericalLayout) throws -> SIMD3<Double> {
        let yaw = view.yawDegrees * .pi / 180, pitch = view.pitchDegrees * .pi / 180
        let direction = Vec3(sin(yaw) * cos(pitch), -sin(pitch), cos(yaw) * cos(pitch))
        let samples = try #require(SphericalSampler(layout: layout, tracks: tracks)).samples(for: direction)
        try #require(!samples.isEmpty)
        return try samples.reduce(into: SIMD3<Double>()) { sum, sample in
            let index = try #require(tracks.firstIndex { $0.id == sample.trackID })
            let x = sample.x / Double(tracks[index].width), y = sample.y / Double(tracks[index].height)
            sum += sample.weight * paint(x: x, y: y, track: index)
        }
    }

    /// Calls `body` with the written file, and removes it.
    @concurrent
    func withAsset<Value: Sendable>(_ body: @Sendable (AVURLAsset) async throws -> Value) async throws -> Value {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("trimly360-\(UUID().uuidString).mov")
        defer { try? FileManager.default.removeItem(at: url) }
        try await write(to: url)
        return try await body(AVURLAsset(url: url))
    }

    private func write(to url: URL) async throws {
        let writer = try AVAssetWriter(outputURL: url, fileType: .mov)
        let format: [String: Any] = [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey as String: width, kCVPixelBufferHeightKey as String: height,
        ]
        let inputs = tracks.map { _ in
            let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
                AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: width, AVVideoHeightKey: height,
                AVVideoColorPropertiesKey: [
                    AVVideoColorPrimariesKey: AVVideoColorPrimaries_ITU_R_709_2,
                    AVVideoTransferFunctionKey: AVVideoTransferFunction_ITU_R_709_2,
                    AVVideoYCbCrMatrixKey: AVVideoYCbCrMatrix_ITU_R_709_2,
                ],
            ])
            input.expectsMediaDataInRealTime = false
            writer.add(input)
            return AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: format)
        }
        guard writer.startWriting() else { throw writer.error ?? CocoaError(.fileWriteUnknown) }
        writer.startSession(atSourceTime: .zero)
        for frame in 0..<3 {
            for (track, adaptor) in inputs.enumerated() {
                while !adaptor.assetWriterInput.isReadyForMoreMediaData {
                    if let error = writer.error { throw error }
                    try await Task.sleep(for: .milliseconds(2))
                }
                adaptor.append(try picture(track, format), withPresentationTime: CMTime(value: Int64(frame), timescale: 30))
            }
        }
        for adaptor in inputs { adaptor.assetWriterInput.markAsFinished() }
        await writer.finishWriting()
        guard writer.status == .completed else { throw writer.error ?? CocoaError(.fileWriteUnknown) }
    }

    private func picture(_ track: Int, _ format: [String: Any]) throws -> CVPixelBuffer {
        var made: CVPixelBuffer?
        CVPixelBufferCreate(nil, width, height, kCVPixelFormatType_32BGRA, format as CFDictionary, &made)
        let pixels = try #require(made)
        CVPixelBufferLockBaseAddress(pixels, [])
        defer { CVPixelBufferUnlockBaseAddress(pixels, []) }
        let base = try #require(CVPixelBufferGetBaseAddress(pixels)).assumingMemoryBound(to: UInt8.self)
        let rowBytes = CVPixelBufferGetBytesPerRow(pixels)
        for y in 0..<height {
            for x in 0..<width {
                let colour = paint(x: (Double(x) + 0.5) / Double(width), y: (Double(y) + 0.5) / Double(height), track: track)
                for channel in 0..<3 { base[y * rowBytes + x * 4 + channel] = UInt8(colour[2 - channel].rounded()) }
                base[y * rowBytes + x * 4 + 3] = 255
            }
        }
        return pixels
    }
}

/// Red, green and blue in the middle of `image`, as a Rec. 709 video codes them.
nonisolated func middle(of image: CGImage) throws -> SIMD3<Double> {
    let space = try #require(CGColorSpace(name: CGColorSpace.coreMedia709))
    var pixel = [UInt8](repeating: 0, count: 4)
    try pixel.withUnsafeMutableBytes { bytes in
        let context = try #require(CGContext(
            data: bytes.baseAddress, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4, space: space,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ))
        context.interpolationQuality = .none
        context.draw(image, in: CGRect(x: -image.width / 2, y: -image.height / 2, width: image.width, height: image.height))
    }
    return SIMD3(Double(pixel[0]), Double(pixel[1]), Double(pixel[2]))
}

/// The same of the frame a player shows of `item` at the start.
@MainActor
func middle(of item: AVPlayerItem) async throws -> SIMD3<Double> {
    let generator = AVAssetImageGenerator(asset: item.asset)
    generator.videoComposition = item.videoComposition
    generator.requestedTimeToleranceBefore = .zero
    generator.requestedTimeToleranceAfter = .zero
    return try middle(of: try await generator.image(at: .zero).image)
}
