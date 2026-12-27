//
//  ProbeAPITests.swift
//  PublicAPITests
//
//  From tracks and bytes to a layout, and from a layout to numbers a renderer can
//  use, with a plain `import`.
//

import TrimlyMediaKit
import AVFoundation
import Foundation
import Testing
import Trimly360Kit

/// A caller's store of lens parameters.
private nonisolated final class CameraStore: SphericalCameraCalibrationStore {
    private(set) var asked: [String] = []
    func rememberCamera(_ calibration: LensCalibration) {}
    func camera(serial: String) -> LensCalibration? {
        asked.append(serial)
        return nil
    }
}

struct ProbeAPITests {
    private let picture = [SphericalVideoTrack(id: 1, width: 3840, height: 1920)]
    private let nothing = MediaDataSource(Data())

    /// Every outcome a caller has to tell apart, without a default case.
    private func describe(_ inspection: SphericalInspection) -> String {
        switch inspection.outcome {
        case .supported(let layout):
            switch layout {
            case let .dualFisheye(source, calibration):
                switch source {
                case .sideBySide: "side by side, \(calibration.source.rawValue)"
                case .twoTracks: "two tracks, \(calibration.source.rawValue)"
                }
            case let .goProEAC(geometry, faceTracks): "faces of \(geometry.face) in \(faceTracks.first) and \(faceTracks.second)"
            case .equirectangular(let bounds): bounds == .full ? "sphere" : "cropped sphere"
            }
        case .unsupported(let reason):
            switch reason {
            case .rawTrackLayout: "track layout"
            case .stereoPacking: "stereo"
            case .cubemap: "cube map"
            case .mesh: "mesh"
            case .invalidBounds: "bounds"
            }
        case .noEvidence: "flat"
        case .notProbed(let reason):
            switch reason {
            case .unsupportedExtension: "extension"
            case .noVideoTrack: "no video"
            }
        }
    }

    @Test func aStitchedVideoWithoutAFileName() throws {
        let tag = SphericalVideoMetadataWriter.sv3dBox(bounds: .full, tool: "Example")
        let request = SphericalProbeRequest(videoTracks: picture)
        let inspection = try request.inspect(reading: MediaDataSource(SyntheticMP4.file(metadata: tag)))
        #expect(describe(inspection) == "sphere")
        #expect(inspection.layout == .equirectangular(.full))
        #expect(inspection.metadata?.projection == .equirectangular(.full))
        #expect(inspection.metadata?.equirectangularBounds?.isUsable == true)
        #expect(inspection.metadata?.stereo == nil)
        #expect(inspection.metadata?.isSphericalV1 == false)
        #expect(inspection.request == request)
        #expect(inspection.rawFormatHint == nil)
        #expect(inspection.layout?.lensTrackIDs == [])
        #expect(inspection.layout?.cameraName == nil)
    }

    @Test func whyThereIsNoLayout() throws {
        #expect(try describe(SphericalProbeRequest(videoTracks: []).inspect(reading: nothing)) == "no video")
        let flat = MediaDataSource(SyntheticMP4.file())
        #expect(try describe(SphericalProbeRequest(pathExtension: "mp4", videoTracks: picture).inspect(reading: flat)) == "flat")
        #expect(try describe(SphericalProbeRequest(pathExtension: "360", videoTracks: picture).inspect(reading: nothing)) == "track layout")
        let stereo = SphericalVideoMetadataWriter.st3dBox(stereo: .topBottom) + SphericalVideoMetadataWriter.sv3dBox(bounds: .full, tool: "")
        let packed = try SphericalProbeRequest(videoTracks: picture).inspect(reading: MediaDataSource(SyntheticMP4.file(metadata: stereo)))
        #expect(describe(packed) == "stereo")
        #expect(packed.metadata?.stereo == .topBottom)
        #expect(throws: MediaInputError.invalidTracks) {
            _ = try SphericalProbeRequest(videoTracks: picture + picture).inspect(reading: nothing)
        }
    }

    @Test func aDeclarationNeedsNoBytes() throws {
        let declared = SphericalProbeRequest(pathExtension: "MOV", videoTracks: picture, declaredProjection: .halfEquirectangular)
        #expect(declared.pathExtension == "mov")
        #expect(declared.declaredProjection == .halfEquirectangular)
        #expect(declared.declaredLayout == .equirectangular(.frontHalf))
        let packed = SphericalProbeRequest(videoTracks: picture, declaredProjection: .equirectangular, declaredViewPacking: .sideBySide)
        #expect(packed.declaredViewPacking == .sideBySide)
        #expect(packed.declaredLayout == nil)
        #expect(try declared.inspectWithoutReading() != nil)
        #expect(try packed.inspectWithoutReading() != nil)
        #expect(try SphericalProbeRequest(videoTracks: picture).inspectWithoutReading() == nil)
        #expect(try SphericalProbeRequest(pathExtension: "360", videoTracks: picture).inspectWithoutReading() == nil)
    }

    @Test func lensesOfANominalCamera() throws {
        let tracks = [SphericalVideoTrack(id: 1, width: 3840, height: 3840), .init(id: 2, width: 3840, height: 3840)]
        let store = CameraStore()
        let inspection = try SphericalProbeRequest(pathExtension: "insv", videoTracks: tracks).inspect(reading: nothing, cameras: store)
        #expect(store.asked.isEmpty)
        #expect(describe(inspection) == "two tracks, nominal")
        #expect(inspection.rawFormatHint == .insta360)
        let layout = try #require(inspection.layout)
        guard case let .dualFisheye(source, calibration) = layout else { Issue.record("two fisheye lenses expected"); return }
        #expect(source.trackIDs == [2, 1])
        #expect(layout.lensTrackIDs == [2, 1])
        #expect(focalLength(of: calibration.lenses[0], model: calibration.model) == calibration.lenses[0].fx)
        #expect(calibration.window.map(windowCorner) == nil)
        #expect(calibration.serial == nil && calibration.cameraModel == nil && calibration.window == nil)
        #expect(calibration.gravity == .none && calibration.downBody == Vec3(1, 0, 0))
        #expect(calibration.areaWidth == 3840 && calibration.areaHeight == 3840)
        #expect(calibration.blendStart < calibration.blendEnd && calibration.blendEnd <= calibration.maxTheta)
        #expect(calibration.lenses.count == 2)
        let lens = calibration.lenses[1]
        #expect(lens.cx == 3840 * 1.5 && lens.cy == 1920)
        #expect(lens.xi != nil && lens.fx != nil && lens.fx == lens.fy && lens.radius == nil && lens.viewToLens == nil)
        #expect(lens.k1 != 0 && lens.k2 != 0 && lens.k3 != 0 && lens.k4 == 0 && lens.k5 == 0 && lens.p1 == 0 && lens.p2 == 0)
        #expect(lens.yaw == 0 && lens.pitch == 0 && lens.roll == 90)
        let rect = try #require(calibration.frameRect(ofLens: 1))
        #expect(rect.x == 3840 && rect.y == 0 && rect.width == 3840 && rect.height == 3840)
        #expect(calibration.frameRect(ofLens: 2) == nil)
        #expect(layout.geometry.regions.map(\.width) == [1, 1] && layout.geometry.regions.map(\.height) == [1, 1])
        #expect(layout.geometry.regions.map(\.x) == [0, 0] && layout.geometry.regions.map(\.y) == [0, 0])
    }

    /// Which parameter a lens has depends on its model.
    private func focalLength(of lens: Lens, model: LensModel) -> Double? {
        switch model {
        case .mei, .kannalaBrandt: lens.fx
        case .equidistant: lens.radius.map { $0 / (100 * .pi / 180) }
        }
    }

    private func windowCorner(_ window: SensorWindow) -> (x: Int, y: Int) {
        ((window.sourceWidth - window.width) / 2 + window.offsetX, (window.sourceHeight - window.height) / 2 + window.offsetY)
    }

    /// A renderer's own look direction, the layout's rotation, and the reference
    /// sampler agree about the middle of the picture.
    @Test func aDirectionInTheSource() throws {
        let tracks = [SphericalVideoTrack(id: 1, width: 4096, height: 1344), .init(id: 6, width: 4096, height: 1344)]
        let inspection = try SphericalProbeRequest(pathExtension: "360", videoTracks: tracks).inspect(reading: nothing)
        #expect(describe(inspection) == "faces of 1344 in 1 and 6")
        let layout = try #require(inspection.layout)
        #expect(layout.cameraName == "GoPro MAX")
        guard case let .goProEAC(geometry, _) = layout else { Issue.record("GoPro faces expected"); return }
        #expect(geometry.trackWidth == 4096 && geometry.trackHeight == 1344 && geometry.startDown == nil)
        #expect(geometry.middle == 2 * geometry.half && geometry.right == geometry.middle + geometry.face)
        #expect(geometry.right + 2 * geometry.half == geometry.trackWidth && geometry.overlap == 32)

        let sampler = try #require(SphericalSampler(layout: layout, tracks: tracks))
        let ahead = sampler.samples(for: Vec3(0, 0, 1))
        #expect(ahead.map(\.trackID) == [1])
        #expect(ahead.map(\.x) == [Double(geometry.middle) + Double(geometry.face) / 2])
        #expect(ahead.map(\.y) == [672] && ahead.map(\.weight) == [1])
        #expect(sampler.samples(for: Vec3(0, 0, -1)).map(\.trackID) == [6])
        #expect(SphericalSampler(layout: layout, tracks: [tracks[0]]) == nil)

        let toInput = try #require(layout.geometry.viewToInputs.first)
        #expect(toInput == geometry.viewToCamera)
        let lookRight = Mat3.rotationY(.pi / 2)
        let direction = (toInput * lookRight).apply(Vec3(0, 0, 1))
        #expect(abs(direction.x - 1) < 1e-12 && abs(direction.z) < 1e-12)
        #expect(toInput.transposed * toInput == .identity)
        #expect(toInput.row(1) == Vec3(0, -1, 0))
        #expect(Mat3.rotationX(0) == Mat3(rows: Vec3(1, 0, 0), Vec3(0, 1, 0), Vec3(0, 0, 1)))
        #expect(layout.geometry.motionMount == .identity)
    }

    @Test func boundsAreChecked() throws {
        let front = try #require(EquirectBounds(left: 0.25, right: 0.25))
        #expect(front == .frontHalf)
        #expect(front.top == 0 && front.bottom == 0 && front.left == 0.25 && front.right == 0.25)
        #expect(EquirectBounds(top: -0.1) == nil)
        #expect(EquirectBounds(left: 0.5, right: 0.5) == nil)
        #expect(EquirectBounds(bottom: 1) == nil)
        #expect(EquirectBounds(top: .nan) == nil)
        #expect(EquirectBounds(right: .infinity) == nil)
    }

    /// A decoded value is what was stored, also when it cannot be shown.
    @Test func storedValuesComeBack() throws {
        let stored = Data(#"{"top":0,"bottom":0,"left":0.5,"right":0.5}"#.utf8)
        #expect(try JSONDecoder().decode(EquirectBounds.self, from: stored).isUsable == false)
        let layout = SphericalLayout.equirectangular(.frontHalf)
        #expect(try JSONDecoder().decode(SphericalLayout.self, from: JSONEncoder().encode(layout)) == layout)
        let request = SphericalProbeRequest(pathExtension: "mp4", videoTracks: picture)
        #expect(try JSONDecoder().decode(SphericalProbeRequest.self, from: JSONEncoder().encode(request)) == request)
    }

    @Test func filesAndAssets() async throws {
        #expect(CameraFileExtensions.isRaw360(pathExtension: "INSV"))
        #expect(CameraFileExtensions.raw.contains("osv"))
        #expect(!SphericalAssetProbe.assetOptions(pathExtension: "osv").isEmpty)
        #expect(SphericalAssetProbe.assetOptions(pathExtension: "mp4").isEmpty)
        // No container with this extension can be a 360° video: the asset is not touched.
        let asset = AVURLAsset(url: URL(fileURLWithPath: "/nonexistent.mkv"))
        #expect(try await SphericalAssetProbe.request(for: asset, pathExtension: "mkv") == nil)
        #expect(try await SphericalAssetProbe.requestParsingExternalTags(for: asset, pathExtension: "mkv") == nil)
    }
}
