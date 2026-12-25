//
//  SphericalImmersivePictureTests.swift
//  Trimly360KitTests
//
//  The picture round an immersed viewer, from a player to the pixels RealityKit
//  draws: the whole sphere, the right way up and not mirrored, where the
//  immersive look says it is. RealityKit runs offscreen here
//  (`RealityRenderer`), so this much does not need a headset.
//

#if os(macOS)
import AVFoundation
import CoreVideo
import Foundation
import Metal
import QuartzCore
import RealityKit
import Testing
@testable import Trimly360Kit

@Suite("Spherical immersive picture")
struct SphericalImmersivePictureTests {
    private struct Stitch {
        let url: URL
        let playable: AVAsset
        let composition: AVVideoComposition
    }

    /// `frameCount` few enough for the queue to keep them all when a test
    /// composes every frame before it takes one.
    private func stitch(frameCount: Int = 3, frames: SphericalPreviewFrames) async throws -> Stitch {
        let (calibration, textures) = try await PatternFrames.leveledX3LensPair()
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("spherical-immersive-\(UUID().uuidString).mov")
        try await SphericalPatternMovie.write(textures, frameCounts: [frameCount, frameCount], to: url)
        let asset = SphericalPatternMovie.asset(at: url)
        let ids = try await asset.loadTracks(withMediaType: .video).map(\.trackID)
        try #require(ids.count == 2)
        let layout = SphericalLayout.dualFisheye(.twoTracks(lens0: ids[0], lens1: ids[1]), calibration)
        let playable = try await SphericalComposition.playableAsset(from: asset, layout: layout)
        // A view that is not the front: the sphere must not turn with it.
        let composition = try await SphericalComposition.videoComposition(
            for: playable, layout: layout, liveView: LiveSphericalView(SphericalView(yawDegrees: 70, pitchDegrees: 20)),
            previewFrames: frames, renderSize: CGSize(width: 192, height: 108),
            configuration: SphericalRenderConfiguration.sourceColor
        )
        return Stitch(url: url, playable: playable, composition: composition)
    }

    @Test("A frame left for the surface is drawn as the whole sphere, whatever the window's view", .stitchesOnGPU)
    func drawsTheWholeSphere() async throws {
        let frames = SphericalPreviewFrames(now: { 0 })
        let surface = NSObject()
        frames.attachDisplay(owner: surface, drawsWholeSphere: true, onActivity: {})
        let stitch = try await stitch(frames: frames)
        defer { try? FileManager.default.removeItem(at: stitch.url) }
        _ = try await SphericalPatternMovie.readFrames(stitch.playable, composition: stitch.composition)
        let shown = try #require(frames.take(at: 1.0 / 30, rate: 1))
        let picture = try SphericalSphereDrawing().stitchedForTesting(shown.frame, size: .init(width: 512, height: 256))
        #expect(PatternFrames.meanPatternError(SphericalPatternMovie.rgba(picture.pixelBuffer), width: 512, height: 256) < 5)
    }

    @Test("When frames cannot wait for the surface, the compositor stitches it a whole sphere", .stitchesOnGPU)
    func compositorFallsBackToTheWholeSphere() async throws {
        let frames = SphericalPreviewFrames(now: { 0 })
        let surface = NSObject()
        frames.attachDisplay(owner: surface, drawsWholeSphere: true, onActivity: {})
        frames.noteRenderingFailed(by: surface)
        #expect(!frames.defersToDisplay)
        #expect(frames.showsWholeSphere)
        let stitch = try await stitch(frameCount: 1, frames: frames)
        defer { try? FileManager.default.removeItem(at: stitch.url) }
        let composed = try #require(try await SphericalPatternMovie.readFrames(stitch.playable, composition: stitch.composition).first)
        // At the sphere's own size, not the composition's.
        try #require(composed.count == 2048 * 1024 * 4)
        #expect(PatternFrames.meanPatternError(composed, width: 2048, height: 1024, every: 8) < 5)
        // Handed back to a window, the next frames are its view again.
        frames.detachDisplay(owner: surface)
        let windowed = try #require(try await SphericalPatternMovie.readFrames(stitch.playable, composition: stitch.composition).first)
        #expect(PatternFrames.meanPatternError(windowed, width: 192, height: 108, view: SphericalView(yawDegrees: 70, pitchDegrees: 20)) < 5)
    }

    /// The window's 16:9 picture is a fraction of the sphere; stretched all
    /// round a viewer its pixels would be 5 a degree.
    @MainActor
    @Test("The sphere the compositor stitches keeps its own size through the player, not the window picture's", .stitchesOnGPU, .timeLimit(.minutes(1)))
    func compositorsSphereIsNotTheWindowsSize() async throws {
        let frames = SphericalPreviewFrames()
        let surface = NSObject()
        frames.attachDisplay(owner: surface, drawsWholeSphere: true, onActivity: {})
        frames.noteRenderingFailed(by: surface)
        let stitch = try await stitch(frameCount: 30, frames: frames)
        defer { try? FileManager.default.removeItem(at: stitch.url) }
        let item = AVPlayerItem(asset: stitch.playable)
        item.videoComposition = stitch.composition
        let output = SphericalPreviewOutput.make()
        item.add(output)
        let player = AVPlayer(playerItem: item)
        player.isMuted = true
        defer { player.replaceCurrentItem(with: nil) }
        var shown: CVPixelBuffer?
        for _ in 0..<1200 where shown == nil {
            let time = output.itemTime(forHostTime: CACurrentMediaTime())
            shown = output.copyPixelBuffer(forItemTime: time, itemTimeForDisplay: nil)
            if shown == nil { try await Task.sleep(for: .milliseconds(16)) }
        }
        let sphere = try #require(shown)
        #expect(SphericalPreviewFrames.isWholeSphere(sphere))
        // The pattern's lenses are tiny, so the smallest sphere does.
        let width = CVPixelBufferGetWidth(sphere), height = CVPixelBufferGetHeight(sphere)
        #expect(width == 2048 && height == 1024, "\(width)×\(height)")
    }

    /// A paused frame is composed once: without being told, the new surface
    /// would wait for a sphere that never comes, and the window afterwards
    /// would show the sphere flat.
    @Test("With the compositor stitching, the frame on screen is composed again for the new kind of surface")
    func recomposesForTheOtherPicture() {
        let frames = SphericalPreviewFrames(now: { 0 })
        let window = NSObject(), immersed = NSObject()
        frames.attachDisplay(owner: window, onActivity: {})
        frames.noteRenderingFailed(by: window)
        #expect(!frames.defersToDisplay)
        let changes = Counter()
        frames.setModeObserver { changes.increment() }
        frames.attachDisplay(owner: immersed, drawsWholeSphere: true, onActivity: {})
        #expect(changes.value == 1)
        frames.detachDisplay(owner: immersed)
        #expect(changes.value == 2)
    }

    private nonisolated final class Counter: @unchecked Sendable {
        // Safety: `count` is read and written only while `lock` is held.
        private let lock = NSLock()
        private var count = 0
        var value: Int { lock.withLock { count } }
        func increment() { lock.withLock { count += 1 } }
    }

    @Test("The whole-sphere mark comes and goes with a recycled buffer")
    func mark() throws {
        var buffer: CVPixelBuffer?
        CVPixelBufferCreate(nil, 8, 4, kCVPixelFormatType_32BGRA, nil, &buffer)
        let pixels = try #require(buffer)
        #expect(!SphericalPreviewFrames.isWholeSphere(pixels))
        SphericalPreviewFrames.markWholeSphere(true, pixels)
        #expect(SphericalPreviewFrames.isWholeSphere(pixels))
        SphericalPreviewFrames.markWholeSphere(false, pixels)
        #expect(!SphericalPreviewFrames.isWholeSphere(pixels))
    }

    /// The whole chain on a real player and RealityKit: what a camera at the
    /// viewer's eye sees ahead, to the right, behind and overhead is the
    /// pattern's colour in those directions — and, zoomed, around the point
    /// the pinch held.
    @MainActor
    @Test("RealityKit shows the player's sphere where the look puts it", .stitchesOnGPU, .timeLimit(.minutes(2)))
    func realityKitShowsTheSphere() async throws {
        let frames = SphericalPreviewFrames()
        let stitch = try await stitch(frameCount: 30, frames: frames)
        defer { try? FileManager.default.removeItem(at: stitch.url) }
        let item = AVPlayerItem(asset: stitch.playable)
        item.videoComposition = stitch.composition
        item.add(SphericalPreviewOutput.make())
        let player = AVPlayer(playerItem: item)
        player.isMuted = true

        let picture = SphericalImmersivePicture()
        picture.attach(player: player, source: SphericalPreviewSource(frames: frames, liveView: LiveSphericalView()))
        defer { picture.detach() }

        let data = SphericalImmersiveMesh()
        var descriptor = MeshDescriptor()
        descriptor.positions = .init(data.positions)
        descriptor.textureCoordinates = .init(data.textureCoordinates)
        descriptor.primitives = .triangles(data.indices)
        let sphere = ModelEntity(mesh: try MeshResource.generate(from: [descriptor]), materials: [VideoMaterial(videoRenderer: picture.renderer)])
        let camera = Entity()
        camera.components.set(PerspectiveCameraComponent(near: 0.001, far: 100, fieldOfViewInDegrees: 60))
        let scene = try RealityRenderer()
        scene.entities.append(contentsOf: [sphere, camera])
        scene.activeCamera = camera
        // `VideoMaterial` undoes RealityKit's tone curve in advance, as
        // visionOS always applies it. Off, a correct picture reads too bright
        // (measured on macOS 27.3: sRGB 128 as 147, 212 as 253).
        scene.cameraSettings.isToneMappingEnabled = true
        let device = try #require(MTLCreateSystemDefaultDevice())
        let format = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm_srgb, width: 64, height: 64, mipmapped: false)
        format.usage = [.renderTarget, .shaderRead]
        format.storageMode = .shared
        let target = try #require(device.makeTexture(descriptor: format))
        let output = try RealityRenderer.CameraOutput(.singleProjection(colorTexture: target))

        let tolerance = 10.0
        /// The middle pixel seen along `direction`.
        func look(_ direction: SIMD3<Float>, with look: SphericalImmersiveLook) async throws -> [Double] {
            sphere.orientation = simd_quatf(angle: Float(look.yaw), axis: [0, 1, 0])
            sphere.position = -SIMD3<Float>(look.eye)
            camera.look(at: direction, from: .zero, upVector: abs(direction.y) > 0.9 ? [0, 0, 1] : [0, 1, 0], relativeTo: nil)
            try await withCheckedThrowingContinuation { (done: CheckedContinuation<Void, any Error>) in
                do {
                    try scene.updateAndRender(deltaTime: 1 / 60, cameraOutput: output, onComplete: { _ in done.resume() })
                } catch {
                    done.resume(throwing: error)
                }
            }
            var pixel = [UInt8](repeating: 0, count: 4)
            target.getBytes(&pixel, bytesPerRow: 64 * 4, from: MTLRegionMake2D(32, 32, 1, 1), mipmapLevel: 0)
            return [Double(pixel[2]), Double(pixel[1]), Double(pixel[0])]
        }
        func difference(_ a: [Double], _ b: [Double]) -> Double { zip(a, b).map { abs($0 - $1) }.max() ?? 0 }
        /// The pattern's colour at a scene direction, for a picture facing
        /// front, as RealityKit renders it: a Rec. 709 video's levels read
        /// with the standard display's 2.4 gamma (BT.1886), in the target's
        /// Display P3 primaries. Measured with flat colours; an unlit
        /// material of the same colour comes back identical.
        func pattern(_ d: SIMD3<Float>) -> [Double] {
            let v = SIMD3<Double>(d) / Double((d * d).sum().squareRoot())
            let light = PatternFrames.colour(Vec3(v.x, -v.y, -v.z)).map { pow($0 / 255, 2.4) }
            let p3 = [
                0.8225 * light[0] + 0.1774 * light[1],
                0.0332 * light[0] + 0.9669 * light[1],
                0.0171 * light[0] + 0.0724 * light[1] + 0.9108 * light[2],
            ]
            return p3.map { 255 * ($0 <= 0.0031308 ? 12.92 * $0 : 1.055 * pow($0, 1 / 2.4) - 0.055) }
        }

        let front = SphericalImmersiveLook(facing: .front)
        var seen: [Double] = []
        for _ in 0..<600 {
            picture.refresh(at: CACurrentMediaTime())
            seen = try await look([0, 0, -1], with: front)
            if picture.shownFrames > 0, difference(seen, pattern([0, 0, -1])) < tolerance { break }
            try await Task.sleep(for: .milliseconds(16))
        }
        #expect(frames.isPresenting)
        for direction: SIMD3<Float> in [[0, 0, -1], [1, 0, 0], [-1, 0, 0], [0, 0, 1], [0, 1, 0], [0.3, 0.4, -0.8], [-0.5, -0.3, -0.6]] {
            let colour = try await look(direction, with: front)
            #expect(difference(colour, pattern(direction)) < tolerance, "\(direction): \(colour) for \(pattern(direction))")
        }
        // Turned to the clip's heading: its content straight ahead.
        let right = try await look([0, 0, -1], with: SphericalImmersiveLook(facing: .right))
        #expect(difference(right, pattern([1, 0, 0])) < tolerance)
        // Zoomed on a point off to the side, that point stays and its
        // neighbour comes from nearer to it.
        let held = SIMD3<Double>(0.6, 0.2, -0.8)
        let zoomed = front.zoomed(by: 3, toward: held)
        let still = try await look(SIMD3<Float>(held), with: zoomed)
        #expect(difference(still, pattern(SIMD3<Float>(held))) < tolerance)
        // The held pixel also passes if zoom is a no-op. Check a second ray
        // on the same paused frame, for both the pinch and the button.
        let ahead = SIMD3<Float>(0, 0, -1)
        let original = try await look(ahead, with: front)
        for scale in [SphericalImmersiveLook.zoomStep, 3] {
            let moved = try await look(ahead, with: front.zoomed(by: scale, toward: held))
            let offset = simd_normalize(held) * (1 - 1 / scale)
            let expected = SIMD3<Float>(Float(offset.x), Float(offset.y), -Float(sqrt(1 - offset.x * offset.x - offset.y * offset.y)))
            #expect(difference(moved, original) > tolerance)
            #expect(difference(moved, pattern(expected)) < tolerance)
        }
    }
}
#endif
