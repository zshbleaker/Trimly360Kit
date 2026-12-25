//
//  SphericalInspectionTests.swift
//  Trimly360KitTests
//
//  What an inspection says when there is no layout, and what it keeps beside
//  the verdict; what every branch reads and in which order; the inputs that
//  are refused; and what the camera store is given and lends.
//

import TrimlyMediaKitTestSupport
@_spi(Trimly360Kit) import TrimlyMediaKit
import Foundation
import Testing
@testable import Trimly360Kit

@Suite("Spherical inspection")
struct SphericalInspectionTests {
    private typealias Track = SphericalVideoTrack
    private typealias Reads = [Range<Int64>]

    private static let squares = [Track(id: 1, width: 3840, height: 3840), Track(id: 2, width: 3840, height: 3840)]
    private static let goPro = [Track(id: 1, width: 4096, height: 1344), Track(id: 6, width: 4096, height: 1344)]
    private static let wide = [Track(id: 1, width: 3840, height: 1920)]

    /// A one-track MP4 with `boxes` in its sample entry.
    private static func movie(_ boxes: [[UInt8]]) -> Data {
        MP4Fixture.file(MP4Fixture.moov([
            MP4Fixture.videoTrack(boxes, width: 3840, height: 1920, trackID: 1, handlerType: "vide"),
        ]), moovAtEnd: true)
    }

    private static func inspectMovie(_ boxes: [UInt8]...) throws -> SphericalInspection {
        try SphericalProbeRequest(pathExtension: "", videoTracks: wide).inspect(reading: MediaDataSource(movie(boxes)))
    }

    private static func reads(_ data: Data, _ operation: (RecordingByteSource) throws -> Void) rethrows -> Reads {
        let source = RecordingByteSource(data)
        try operation(source)
        return source.reads.map { $0.offset..<($0.offset + Int64($0.count)) }
    }

    // MARK: - Stitched files

    @Test("a mesh in a file with no name is named, its metadata kept")
    func mesh() throws {
        let inspection = try Self.inspectMovie(MP4Fixture.sv3dProjection(MP4Fixture.mshp()))
        #expect(inspection.outcome == .unsupported(.mesh))
        #expect(inspection.metadata?.projection == .mesh)
        #expect(inspection.layout == nil)
        #expect(inspection.rawFormatHint == nil)
        #expect(inspection.request?.videoTracks == Self.wide)
    }

    @Test("a cube map is named")
    func cubemap() throws {
        let inspection = try Self.inspectMovie(MP4Fixture.sv3dProjection(MP4Fixture.fullBox("cbmp", MP4Fixture.zeros(8))))
        #expect(inspection.outcome == .unsupported(.cubemap))
        #expect(inspection.metadata?.projection == .cubemap)
    }

    @Test("a stereo sphere is refused for its packing first, whatever its projection")
    func stereoSphere() throws {
        for (mode, stereo) in [(1, StereoMode.topBottom), (2, .leftRight)] {
            for projection in [MP4Fixture.sv3dEquirectangular(), MP4Fixture.sv3dProjection(MP4Fixture.mshp())] {
                let inspection = try Self.inspectMovie(MP4Fixture.st3d(stereoMode: mode), projection)
                #expect(inspection.outcome == .unsupported(.stereoPacking))
                #expect(inspection.metadata?.stereo == stereo)
                #expect(inspection.metadata?.projection != nil)
            }
        }
    }

    @Test("a stereo mode alone is no evidence of a sphere, and stays visible")
    func stereoAlone() throws {
        let inspection = try Self.inspectMovie(MP4Fixture.st3d(stereoMode: 2))
        #expect(inspection.outcome == .noEvidence)
        #expect(inspection.metadata?.stereo == .leftRight)
        #expect(inspection.metadata?.projection == nil)
    }

    @Test("bounds that leave no picture are invalid, and stay visible")
    func invalidBounds() throws {
        let inspection = try Self.inspectMovie(MP4Fixture.sv3dEquirectangular(left: 0.5, right: 0.5))
        #expect(inspection.outcome == .unsupported(.invalidBounds))
        #expect(inspection.metadata?.equirectangularBounds == EquirectBounds(declaredTop: 0, left: 0.5, right: 0.5))
    }

    @Test("a mono sphere is supported, with the metadata it was read from; a flat file has neither")
    func supportedAndFlat() throws {
        let sphere = try Self.inspectMovie(MP4Fixture.st3d(stereoMode: 0), MP4Fixture.sv3dEquirectangular())
        #expect(sphere.outcome == .supported(.equirectangular(.full)))
        #expect(sphere.layout == .equirectangular(.full))
        #expect(sphere.metadata?.stereo == .mono)
        let flat = try Self.inspectMovie()
        #expect(flat.outcome == .noEvidence)
        #expect(flat.metadata == nil)
    }

    @Test("a declared projection decides without a read, and leaves no metadata")
    func declared() throws {
        let data = Self.movie([MP4Fixture.sv3dProjection(MP4Fixture.mshp())])
        let cases: [(DeclaredProjection, DeclaredViewPacking?, SphericalProbeOutcome)] = [
            (.equirectangular, nil, .supported(.equirectangular(.full))),
            (.halfEquirectangular, nil, .supported(.equirectangular(.frontHalf))),
            (.equirectangular, .sideBySide, .unsupported(.stereoPacking)),
            (.halfEquirectangular, .other, .unsupported(.stereoPacking)),
        ]
        for (projection, packing, outcome) in cases {
            let request = SphericalProbeRequest(
                pathExtension: "mp4", videoTracks: Self.wide, declaredProjection: projection, declaredViewPacking: packing
            )
            let reads = try Self.reads(data) { source in
                let inspection = try request.inspect(reading: source)
                #expect(inspection.outcome == outcome)
                #expect(inspection.metadata == nil)
                #expect(inspection.request == request)
            }
            #expect(reads.isEmpty)
        }
        for projection in [DeclaredProjection.rectilinear, .other] {
            let request = SphericalProbeRequest(pathExtension: "mp4", videoTracks: Self.wide, declaredProjection: projection)
            #expect(try request.inspect(reading: MediaDataSource(data)).outcome == .unsupported(.mesh))
        }
    }

    // MARK: - Raw recordings

    @Test("two square tracks named insv without a trailer: the extension's rules, a nominal calibration")
    func nominalInsta360() throws {
        let request = SphericalProbeRequest(pathExtension: "INSV", videoTracks: Self.squares)
        let inspection = try request.inspect(reading: MediaDataSource(Insta360Stub.x5Video(trailer: false)))
        #expect(inspection.rawFormatHint == .insta360)
        #expect(inspection.metadata == nil)
        guard case let .supported(.dualFisheye(_, calibration)) = inspection.outcome else {
            Issue.record("expected dual fisheye, got \(inspection.outcome)"); return
        }
        #expect(calibration.source == .nominal)
    }

    @Test("tracks that fit no layout of the extension's camera: rawTrackLayout, and no try at the boxes")
    func rawTrackLayout() throws {
        let sphere = Self.movie([MP4Fixture.sv3dEquirectangular()])
        for (ext, hint) in [("insv", RawSphericalFormat.insta360), ("osv", .dji), ("360", .goPro)] {
            let inspection = try SphericalProbeRequest(pathExtension: ext, videoTracks: [
                Track(id: 1, width: 1920, height: 1080),
            ]).inspect(reading: MediaDataSource(sphere))
            #expect(inspection.outcome == .unsupported(.rawTrackLayout), Comment(rawValue: ext))
            #expect(inspection.rawFormatHint == hint)
            #expect(inspection.metadata == nil)
        }
    }

    // MARK: - Read order

    @Test("an Insta360 trailer is read once, whether or not the tracks fit and with a camera store")
    func insta360Reads() throws {
        let data = Insta360Stub.x5Video()
        let trailer = try Self.reads(data) { _ = try Insta360TrailerReader.read($0) }
        #expect(!trailer.isEmpty)
        for tracks in [Self.squares, [Self.squares[0]]] {
            let request = SphericalProbeRequest(pathExtension: "insv", videoTracks: tracks)
            #expect(try Self.reads(data) { _ = try request.inspect(reading: $0) } == trailer)
            #expect(try Self.reads(data) { _ = try request.inspect(reading: $0, cameras: CameraStore()) } == trailer)
        }
    }

    @Test("a DJI file's camd is read before its tracks are judged, its djmd only when they fit")
    func djiReads() throws {
        let data = DJIOSVStub.osvFile()
        let camd = try Self.reads(data) { _ = try DJICamdBox.read($0) }
        let start = try Self.reads(data) { _ = try DJIAttitude.startDown($0) }
        #expect(!camd.isEmpty && !start.isEmpty)
        let fits = SphericalProbeRequest(pathExtension: "osv", videoTracks: Self.squares)
        #expect(try Self.reads(data) { _ = try fits.inspect(reading: $0) } == camd + start)
        let misfit = SphericalProbeRequest(pathExtension: "osv", videoTracks: [Self.squares[0]])
        #expect(try Self.reads(data) { _ = try misfit.inspect(reading: $0) } == camd)
    }

    @Test("a GoPro file's tracks are judged before anything is read")
    func goProReads() throws {
        let data = GoProStub.fileWithGravity()
        let start = try Self.reads(data) { _ = try GoProGravityReader.startDown($0) }
        #expect(!start.isEmpty)
        let fits = SphericalProbeRequest(pathExtension: "360", videoTracks: Self.goPro)
        #expect(try Self.reads(data) { _ = try fits.inspect(reading: $0) } == start)
        let misfit = SphericalProbeRequest(pathExtension: "360", videoTracks: [Self.goPro[0]])
        #expect(try Self.reads(data) { _ = try misfit.inspect(reading: $0) }.isEmpty)
    }

    @Test("the boxes are read as the metadata reader reads them, once")
    func stitchedReads() throws {
        let data = Self.movie([MP4Fixture.sv3dEquirectangular()])
        let boxes = try Self.reads(data) { _ = try SphericalVideoMetadataReader.read($0) }
        let request = SphericalProbeRequest(pathExtension: "mp4", videoTracks: Self.wide)
        #expect(try Self.reads(data) { _ = try request.inspect(reading: $0) } == boxes)
    }

    // MARK: - Inputs

    @Test("no video track: not probed, nothing read, whatever the extension", arguments: ["insv", "osv", "360", "mp4", ""])
    func noTracks(ext: String) throws {
        let request = SphericalProbeRequest(pathExtension: ext, videoTracks: [], declaredProjection: .equirectangular)
        let inspection = try request.inspect(reading: Unreadable())
        #expect(inspection.outcome == .notProbed(.noVideoTrack))
        #expect(inspection.request == request)
        #expect(inspection.layout == nil)
    }

    @Test("tracks no file could have throw before any read", arguments: ["insv", "osv", "360", "mp4"])
    func invalidTracks(ext: String) {
        let invalid: [[Track]] = [
            [Track(id: 1, width: 3840, height: 3840), Track(id: 1, width: 3840, height: 3840)],
            [Track(id: 0, width: 3840, height: 3840)],
            [Track(id: -2, width: 3840, height: 3840)],
            [Track(id: 1, width: -3840, height: 3840)],
            [Track(id: 1, width: 3840, height: -1)],
        ]
        for tracks in invalid {
            let request = SphericalProbeRequest(pathExtension: ext, videoTracks: tracks, declaredProjection: .equirectangular)
            #expect(throws: MediaInputError.invalidTracks) { try request.inspect(reading: Unreadable()) }
        }
    }

    @Test("a size of zero is no error, only no layout")
    func zeroSize() throws {
        let zero = [Track(id: 1, width: 0, height: 0), Track(id: 2, width: 0, height: 0)]
        for ext in ["insv", "osv", "360"] {
            let request = SphericalProbeRequest(pathExtension: ext, videoTracks: zero)
            #expect(try request.inspect(reading: MediaDataSource(Data())).outcome == .unsupported(.rawTrackLayout))
        }
        #expect(try SphericalProbeRequest(pathExtension: "mp4", videoTracks: zero)
            .inspect(reading: MediaDataSource(Data())).outcome == .noEvidence)
    }

    @Test("a failed read is thrown as it is, never a verdict")
    func readFailure() {
        for (ext, tracks) in [("insv", Self.squares), ("osv", Self.squares), ("360", Self.goPro), ("mp4", Self.wide)] {
            #expect(throws: CocoaError(.fileReadUnknown)) {
                try SphericalProbeRequest(pathExtension: ext, videoTracks: tracks).inspect(reading: Unreadable())
            }
        }
    }

    @Test("a skipped file has no request, and so no format")
    func skipped() {
        let inspection = SphericalInspection(skipped: .unsupportedExtension)
        #expect(inspection.outcome == .notProbed(.unsupportedExtension))
        #expect(inspection.request == nil && inspection.rawFormatHint == nil && inspection.metadata == nil)
    }

    private struct Unreadable: MediaByteSource {
        var length: Int64 { 4096 }
        func read(at offset: Int64, count: Int) throws -> Data { throw CocoaError(.fileReadUnknown) }
    }
}

// MARK: - The camera store

/// Keeps what it is given, unchecked, as a host's store may.
private final class CameraStore: SphericalCameraCalibrationStore {
    var kept: [LensCalibration] = []
    func rememberCamera(_ calibration: LensCalibration) { kept.append(calibration) }
    func camera(serial: String) -> LensCalibration? { kept.last { $0.serial == serial } }
}

@Suite("Spherical camera store")
struct SphericalCameraStoreTests {
    private let sideBySide = SphericalProbeRequest(pathExtension: "insv", videoTracks: [.init(id: 1, width: 5760, height: 2880)])

    private func calibration(_ data: Data, _ store: CameraStore) throws -> LensCalibration {
        let layout = try #require(try sideBySide.inspect(reading: MediaDataSource(data), cameras: store).layout)
        guard case let .dualFisheye(_, calibration) = layout else {
            throw CocoaError(.featureUnsupported)
        }
        return calibration
    }

    @Test("the store gets the camera without the recording; the inspection keeps both")
    func storeReceivesCamera() throws {
        let store = CameraStore()
        let own = try calibration(Insta360Stub.x3Video(), store)
        #expect(own.window != nil)
        #expect(own.gravity == .imu)
        #expect(own.downBody != Leveling.uprightDown)
        let kept = try #require(store.kept.first)
        #expect(store.kept.count == 1)
        #expect(kept.window == nil)
        #expect(kept.gravity == .none)
        #expect(kept.downBody == Leveling.uprightDown)
        #expect(kept.serial == Insta360Stub.x3Serial)
        #expect(kept.source == .file)
        #expect(kept.lenses == own.lenses)
    }

    @Test("a nominal calibration, or one with no serial, is not offered")
    func storeIsNotOfferedOthers() throws {
        let store = CameraStore()
        #expect(try calibration(Insta360Stub.x3Video(trailer: false), store).source == .nominal)
        let noCalibration = Insta360Stub.x3Metadata(offsetV1: nil, offsetV3: nil)
        #expect(try calibration(Insta360Stub.x3Video(metadata: noCalibration), store).source == .nominal)
        for serial in [[], Insta360Stub.pbStringField(1, "")] {
            let nameless = serial + Insta360Stub.pbStringField(54, Insta360Stub.x3OffsetV3)
            #expect(try calibration(Insta360Stub.x3Video(metadata: nameless), store).source == .file)
        }
        #expect(store.kept.isEmpty)
    }

    @Test("a borrowed camera carries this file's window and gravity, never the record's")
    func borrowing() throws {
        let store = CameraStore()
        // An old record that still holds its own recording's window and gravity.
        var stale = try calibration(Insta360Stub.x3Video(), CameraStore())
        stale.window = SensorWindow(sourceWidth: 100, sourceHeight: 100, width: 50, height: 50)
        stale.downBody = Vec3(0, 0, 1)
        store.kept = [stale]

        // This file has a serial and nothing else: no window, no gravity.
        let bare = Insta360Stub.x5Video(metadata: Insta360Stub.pbStringField(1, Insta360Stub.x3Serial))
        let upright = try calibration(bare, store)
        #expect(upright.source == .cachedSerial)
        #expect(upright.lenses == stale.lenses)
        #expect(upright.window == nil)
        #expect(upright.gravity == .none)
        #expect(upright.downBody == Leveling.uprightDown)

        // This one lost only its calibration strings.
        let own = try calibration(Insta360Stub.x3Video(), CameraStore())
        let stripped = Insta360Stub.x3Video(metadata: Insta360Stub.x3Metadata(offsetV1: nil, offsetV3: nil))
        let levelled = try calibration(stripped, store)
        #expect(levelled.source == .cachedSerial)
        #expect(levelled.window == own.window)
        #expect(levelled.gravity == .imu)
        #expect(levelled.downBody == own.downBody)
        #expect(store.kept == [stale], "a borrowed camera is not stored again")
    }
}
