//
//  SphericalProbeTests.swift
//  Trimly360KitTests
//
//  The layouts a probe finds: from a file extension, the sizes
//  of the video tracks and a byte source that reads only the head and the
//  tail of the file, to a `SphericalLayout` — or nothing for a flat video.
//  The three stub files of the cameras, the stitched equirectangular files,
//  the nominal fallbacks, and the read budget: a few hundred KB of the head
//  and the tail. Why a file has no layout is `SphericalInspectionTests`'.
//

@_spi(Trimly360Kit) import TrimlyMediaKit
import Foundation
import Testing
@testable import Trimly360Kit

@Suite("Spherical probe")
struct SphericalProbeTests {
    private func probe(
        _ data: Data,
        extension ext: String,
        tracks: [SphericalProbe.VideoTrack],
        declaredProjection: DeclaredProjection? = nil
    ) throws -> (SphericalLayout?, RecordingByteSource) {
        let source = RecordingByteSource(data)
        let request = SphericalProbeRequest(pathExtension: ext, videoTracks: tracks, declaredProjection: declaredProjection)
        let layout = try request.inspect(reading: source).layout
        return (layout, source)
    }

    private let twoSquareTracks = [SphericalProbe.VideoTrack(id: 1, width: 3840, height: 3840), SphericalProbe.VideoTrack(id: 2, width: 3840, height: 3840)]

    @Test("the raw extensions name the camera, case aside; proxies and stitched photos do not")
    func extensions() {
        #expect(CameraFileExtensions.rawFormat(pathExtension: "insv") == .insta360)
        #expect(CameraFileExtensions.rawFormat(pathExtension: "INSV") == .insta360)
        #expect(CameraFileExtensions.rawFormat(pathExtension: "osv") == .dji)
        #expect(CameraFileExtensions.rawFormat(pathExtension: "OSV") == .dji)
        #expect(CameraFileExtensions.rawFormat(pathExtension: "360") == .goPro)
        for ext in ["lrv", "lrf", "36p", "insp", "mp4", "mov", ""] {
            #expect(CameraFileExtensions.rawFormat(pathExtension: ext) == nil, Comment(rawValue: ext))
            #expect(!CameraFileExtensions.isRaw360(pathExtension: ext), Comment(rawValue: ext))
        }
        #expect(CameraFileExtensions.isRaw360(pathExtension: "insv"))
        #expect(CameraFileExtensions.raw == ["insv", "osv", "360"])
    }

    // MARK: - Insta360

    @Test("an X5 two-track video: lens 1 in track 0 by field 80, the V6 calibration, the window of field 27")
    func x5() throws {
        let (layout, source) = try probe(Insta360Stub.x5Video(), extension: "insv", tracks: twoSquareTracks)
        guard case let .dualFisheye(tracks, calibration)? = layout else {
            Issue.record("expected a dual fisheye layout, got \(String(describing: layout))"); return
        }
        #expect(tracks == .twoTracks(lens0: 2, lens1: 1))
        #expect(calibration.model == .mei)
        #expect(calibration.source == .file)
        #expect(calibration.cameraModel == Insta360Stub.x5Model)
        #expect(calibration.lenses[0].k4 == Insta360Stub.x5K4)
        #expect(calibration.window == SensorWindow(sourceWidth: 5376, sourceHeight: 5376, width: 5312, height: 5312, offsetX: 0, offsetY: 0))
        #expect(source.bytesRead < 300 * 1024, "\(source.reads)")
        #expect(layout?.lensTrackIDs == [2, 1])
        #expect(layout?.isRawCameraFile == true)
        #expect(layout?.cameraName == Insta360Stub.x5Model)
    }

    @Test("field 80 = 2 puts lens 0 in track 0; without a trailer the X3 nominal calibration is taken")
    func insta360Order() throws {
        let swapped = try probe(Insta360Stub.x5Video(metadata: Insta360Stub.x5Metadata(trackOrder: 2)), extension: "insv", tracks: twoSquareTracks).0
        guard case let .dualFisheye(tracks, _)? = swapped else { Issue.record("expected dual fisheye"); return }
        #expect(tracks == .twoTracks(lens0: 1, lens1: 2))

        let noTrailer = try probe(Insta360Stub.x5Video(trailer: false), extension: "insv", tracks: twoSquareTracks).0
        guard case let .dualFisheye(order, nominal)? = noTrailer else { Issue.record("expected dual fisheye"); return }
        #expect(order == .twoTracks(lens0: 2, lens1: 1), "the documented order of the X4 / X5 stands without a trailer")
        #expect(nominal.source == .nominal)
        #expect(nominal.canvasSquare == 3840)
        #expect(nominal.window == nil)
    }

    @Test("an X3 side-by-side video: one track of two squares, the V3 calibration, levelled by the IMU")
    func x3SideBySide() throws {
        let tracks = [SphericalProbe.VideoTrack(id: 1, width: 5760, height: 2880)]
        let layout = try probe(Insta360Stub.x3Video(), extension: "insv", tracks: tracks).0
        guard case let .dualFisheye(source, calibration)? = layout else { Issue.record("expected dual fisheye"); return }
        #expect(source == .sideBySide(trackID: 1))
        #expect(calibration.model == .mei)
        #expect(calibration.gravity == .imu)
        #expect(calibration.downBody != Vec3(1, 0, 0))
        #expect(calibration.window == SensorWindow(sourceWidth: 5952, sourceHeight: 5952, width: 5984, height: 5984, offsetX: 0, offsetY: 0))
        #expect(layout?.lensTrackIDs == [1])
    }

    @Test("an Insta360 file whose tracks fit neither layout gives nothing")
    func insta360Misfit() throws {
        // One square track: a member of a split pair, whose other lens is in another file
        #expect(try probe(Insta360Stub.x5Video(), extension: "insv", tracks: [SphericalProbe.VideoTrack(id: 1, width: 3840, height: 3840)]).0 == nil)
        // Two tracks of different sizes
        let odd = [SphericalProbe.VideoTrack(id: 1, width: 3840, height: 3840), SphericalProbe.VideoTrack(id: 2, width: 1920, height: 1080)]
        #expect(try probe(Insta360Stub.x5Video(), extension: "insv", tracks: odd).0 == nil)
    }

    // MARK: - DJI

    @Test("an Osmo 360 file: stream 0 is lens 0 (rear), the camd calibration; nominal without a camd box")
    func dji() throws {
        let (layout, source) = try probe(DJIOSVStub.osvFile(), extension: "osv", tracks: twoSquareTracks)
        guard case let .dualFisheye(tracks, calibration)? = layout else { Issue.record("expected dual fisheye"); return }
        #expect(tracks == .twoTracks(lens0: 1, lens1: 2))
        #expect(calibration.model == .kannalaBrandt)
        #expect(calibration.source == .file)
        #expect(calibration.serial == DJIOSVStub.serial)
        #expect(source.bytesRead < 300 * 1024, "\(source.reads)")
        #expect(layout?.cameraName == "Osmo 360")

        let bare = MP4Fixture.file(DJIOSVStub.osvMoov(), moovAtEnd: true)
        let nominal = try probe(bare, extension: "osv", tracks: twoSquareTracks).0
        guard case let .dualFisheye(_, fallback)? = nominal else { Issue.record("expected dual fisheye"); return }
        #expect(fallback.source == .nominal)
        #expect(fallback.model == .kannalaBrandt)
        #expect(try probe(DJIOSVStub.osvFile(), extension: "osv", tracks: [twoSquareTracks[0]]).0 == nil)
    }

    // MARK: - GoPro

    @Test("a GoPro MAX file: the first two video tracks, the EAC geometry and an upright view")
    func goPro() throws {
        let tracks = [SphericalProbe.VideoTrack(id: 1, width: 4096, height: 1344), SphericalProbe.VideoTrack(id: 6, width: 4096, height: 1344)]
        let (layout, source) = try probe(GoProStub.file(), extension: "360", tracks: tracks)
        guard case let .goProEAC(geometry, faceTracks)? = layout else { Issue.record("expected EAC"); return }
        #expect(geometry == GoProEACGeometry(trackWidth: 4096, trackHeight: 1344))
        #expect(geometry.viewToCamera == Mat3([1, 0, 0, 0, -1, 0, 0, 0, 1]))
        #expect(faceTracks == FaceTrackPair(first: 1, second: 6))
        #expect(source.bytesRead < 128 * 1024, "optional gravity probing stays bounded")
        #expect(layout?.lensTrackIDs == [1, 6])
        #expect(layout?.cameraName == "GoPro MAX")

        let max2 = [SphericalProbe.VideoTrack(id: 1, width: 5952, height: 1920), SphericalProbe.VideoTrack(id: 6, width: 5952, height: 1920)]
        guard case let .goProEAC(geometry2, _)? = try probe(GoProStub.file(width: 5952, height: 1920, bitDepth: 10), extension: "360", tracks: max2).0 else {
            Issue.record("expected EAC"); return
        }
        #expect(geometry2.face == 1920 && geometry2.viewToCamera == Mat3([1, 0, 0, 0, -1, 0, 0, 0, 1]))

        let misfit = [SphericalProbe.VideoTrack(id: 1, width: 4096, height: 1344), SphericalProbe.VideoTrack(id: 6, width: 4160, height: 1344)]
        #expect(try probe(GoProStub.file(secondWidth: 4160), extension: "360", tracks: misfit).0 == nil)
        #expect(try probe(GoProStub.file(), extension: "360", tracks: [tracks[0]]).0 == nil)
    }

    // MARK: - Stitched files

    @Test("an MP4 with sv3d equi is an equirectangular layout; a flat MP4 is nothing")
    func stitched() throws {
        let track = MP4Fixture.videoTrack([MP4Fixture.st3d(stereoMode: 0), MP4Fixture.sv3dEquirectangular()], width: 7680, height: 3840, trackID: 1, handlerType: "vide")
        let tracks = [SphericalProbe.VideoTrack(id: 1, width: 7680, height: 3840)]
        let (layout, source) = try probe(MP4Fixture.file(MP4Fixture.moov([track]), moovAtEnd: true), extension: "mp4", tracks: tracks)
        #expect(layout == .equirectangular(.full))
        #expect(layout?.lensTrackIDs == [])
        #expect(layout?.isRawCameraFile == false)
        #expect(source.bytesRead < 100 * 1024)

        let cropped = MP4Fixture.videoTrack([MP4Fixture.sv3dEquirectangular(left: 0.25, right: 0.25)], width: 3840, height: 3840, trackID: 1, handlerType: "vide")
        #expect(try probe(MP4Fixture.file(MP4Fixture.moov([cropped])), extension: "mov", tracks: tracks).0
                == .equirectangular(EquirectBounds(declaredTop: 0, bottom: 0, left: 0.25, right: 0.25)))

        let flat = MP4Fixture.videoTrack([], width: 1920, height: 1080, trackID: 1, handlerType: "vide")
        #expect(try probe(MP4Fixture.file(MP4Fixture.moov([flat])), extension: "mp4", tracks: tracks).0 == nil)
        // A 2:1 frame alone is not a 360 file
        let twoToOne = MP4Fixture.videoTrack([], width: 3840, height: 1920, trackID: 1, handlerType: "vide")
        #expect(try probe(MP4Fixture.file(MP4Fixture.moov([twoToOne])), extension: "mp4", tracks: tracks).0 == nil)
    }

    @Test("stereo files, cube maps and meshes are left alone")
    func unsupportedStitched() throws {
        let tracks = [SphericalProbe.VideoTrack(id: 1, width: 3840, height: 3840)]
        let stereo = MP4Fixture.videoTrack([MP4Fixture.st3d(stereoMode: 1), MP4Fixture.sv3dEquirectangular()], width: 3840, height: 3840, trackID: 1, handlerType: "vide")
        #expect(try probe(MP4Fixture.file(MP4Fixture.moov([stereo])), extension: "mp4", tracks: tracks).0 == nil)
        let mesh = MP4Fixture.videoTrack([MP4Fixture.sv3dProjection(MP4Fixture.mshp())], width: 3840, height: 3840, trackID: 1, handlerType: "vide")
        #expect(try probe(MP4Fixture.file(MP4Fixture.moov([mesh])), extension: "mp4", tracks: tracks).0 == nil)
    }

    @Test("a projection the format description declares stands in for the boxes")
    func declaredProjection() throws {
        let flat = MP4Fixture.file(MP4Fixture.moov([MP4Fixture.videoTrack([], width: 4096, height: 2048, trackID: 1, handlerType: "vide")]))
        let tracks = [SphericalProbe.VideoTrack(id: 1, width: 4096, height: 2048)]
        #expect(try probe(flat, extension: "mov", tracks: tracks, declaredProjection: .equirectangular).0 == .equirectangular(.full))
        #expect(try probe(flat, extension: "mov", tracks: tracks, declaredProjection: .halfEquirectangular).0
                == .equirectangular(EquirectBounds(declaredTop: 0, bottom: 0, left: 0.25, right: 0.25)))
        #expect(try probe(flat, extension: "mov", tracks: tracks, declaredProjection: .rectilinear).0 == nil)
        // The declaration wins over the boxes, and a raw extension is never a stitched file
        let raw = try probe(Insta360Stub.x5Video(), extension: "insv", tracks: twoSquareTracks, declaredProjection: .equirectangular).0
        #expect(raw?.isRawCameraFile == true)
    }

    // MARK: - The layout as data

    @Test("a layout round-trips through Codable, the calibration included")
    func codable() throws {
        let x5 = try #require(probe(Insta360Stub.x5Video(), extension: "insv", tracks: twoSquareTracks).0)
        let dji = try #require(probe(DJIOSVStub.osvFile(), extension: "osv", tracks: twoSquareTracks).0)
        let gopro = try #require(probe(GoProStub.file(), extension: "360",
            tracks: [SphericalProbe.VideoTrack(id: 1, width: 4096, height: 1344), SphericalProbe.VideoTrack(id: 6, width: 4096, height: 1344)]).0)
        for layout in [x5, dji, gopro, SphericalLayout.equirectangular(EquirectBounds(declaredTop: 0.1, bottom: 0, left: 0.25, right: 0.25))] {
            let data = try JSONEncoder().encode(layout)
            let decoded = try JSONDecoder().decode(SphericalLayout.self, from: data)
            #expect(decoded == layout)
            #expect(decoded.hashValue == layout.hashValue)
        }
    }
}
