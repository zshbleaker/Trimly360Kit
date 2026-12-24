//
//  SphericalVideoMetadataTests.swift
//  Trimly360KitTests
//
//  Spherical Video V2 (st3d, sv3d/proj/equi) and V1 (the uuid XML) in the
//  sample entry of the video track, read with a head-or-tail moov; and the
//  V2 injection into a file written with its moov after the media data (what
//  AVAssetWriter writes), which must leave the mdat bytes alone and fix every
//  parent box size on the way down.
//

import Foundation
import Testing
@testable import Trimly360Kit

@Suite("Spherical video metadata")
struct SphericalVideoMetadataTests {
    typealias M = MP4Fixture

    private func read(_ data: Data) throws -> (SphericalVideoMetadata?, RecordingByteSource) {
        let source = RecordingByteSource(data)
        return (try SphericalVideoMetadataReader.read(source), source)
    }

    private func video(_ children: [[UInt8]], width: Int = 3840, height: Int = 1920) -> [UInt8] {
        M.videoTrack(children, width: width, height: height, trackID: 1, handlerType: "vide")
    }

    @Test("reads a full equirectangular projection and a mono st3d, moov at the head or at the end")
    func fullEquirect() throws {
        let moov = M.moov([M.audioTrack(trackID: 2, handlerType: "soun"), video([M.st3d(stereoMode: 0), M.sv3dEquirectangular()])])
        for atEnd in [false, true] {
            let (metadata, source) = try read(M.file(moov, moovAtEnd: atEnd))
            let m = try #require(metadata)
            #expect(m.stereo == .mono)
            #expect(m.projection == .equirectangular(.full))
            #expect(!m.isSphericalV1)
            #expect(source.bytesRead < 100 * 1024, "head and moov only: \(source.reads)")
        }
    }

    @Test("reads the crop of a VR180 equi, a mesh, a cube map and the stereo modes")
    func projections() throws {
        let cropped = try #require(read(M.file(M.moov([video([M.st3d(stereoMode: 2), M.sv3dEquirectangular(left: 0.25, right: 0.25)])]))).0)
        #expect(cropped.stereo == .leftRight)
        #expect(cropped.projection == .equirectangular(EquirectBounds(declaredTop: 0, bottom: 0, left: 0.25, right: 0.25)))
        #expect(cropped.equirectangularBounds?.isHalfSphere == true)

        let mesh = try #require(read(M.file(M.moov([video([M.st3d(stereoMode: 1), M.sv3dProjection(M.mshp())])]))).0)
        #expect(mesh.stereo == .topBottom && mesh.projection == .mesh)

        let cube = try #require(read(M.file(M.moov([video([M.sv3dProjection(M.fullBox("cbmp", M.zeros(8)))])]))).0)
        #expect(cube.stereo == nil && cube.projection == .cubemap)
    }

    @Test("reads the XML of Spherical Video V1 in the uuid box of the track")
    func sphericalV1() throws {
        let xml = """
        <?xml version="1.0"?><rdf:SphericalVideo xmlns:rdf="http://www.w3.org/1999/02/22-rdf-syntax-ns#" \
        xmlns:GSpherical="http://ns.google.com/videos/1.0/spherical/"><GSpherical:Spherical>true</GSpherical:Spherical>\
        <GSpherical:Stitched>true</GSpherical:Stitched><GSpherical:StereoMode>mono</GSpherical:StereoMode>\
        <GSpherical:ProjectionType>equirectangular</GSpherical:ProjectionType></rdf:SphericalVideo>
        """
        let uuid: [UInt8] = [0xFF, 0xCC, 0x82, 0x63, 0xF8, 0x55, 0x4A, 0x93, 0x88, 0x14, 0x58, 0x7A, 0x02, 0x52, 0x1F, 0xDD]
        let track = M.box("trak", M.tkhd(trackID: 1) + M.box("uuid", uuid + Array(xml.utf8))
            + M.box("mdia", M.mdhd() + M.hdlr("vide") + M.box("minf", M.box("stbl", M.sampleDescription("avc1", [], width: 4096, height: 2048)))))
        let metadata = try #require(read(M.file(M.moov([track]))).0)
        #expect(metadata.isSphericalV1)
        #expect(metadata.stereo == .mono)
        #expect(metadata.projection == .equirectangular(.full))

        let cropped = xml.replacingOccurrences(of: "</rdf:SphericalVideo>",
            with: "<GSpherical:CroppedAreaImageWidthPixels>2048</GSpherical:CroppedAreaImageWidthPixels><GSpherical:FullPanoWidthPixels>4096</GSpherical:FullPanoWidthPixels></rdf:SphericalVideo>")
        let half = M.box("trak", M.tkhd(trackID: 1) + M.box("uuid", uuid + Array(cropped.utf8)) + M.box("mdia", M.mdhd() + M.hdlr("vide")
            + M.box("minf", M.box("stbl", M.sampleDescription("avc1", [], width: 4096, height: 2048)))))
        let halfMetadata = try #require(read(M.file(M.moov([half]))).0)
        #expect(halfMetadata.equirectangularBounds?.isHalfSphere == true)
    }

    @Test("gives nothing for a file without spherical boxes, a file that is not an MP4, or an empty one")
    func nothing() throws {
        #expect(try read(M.file(M.moov([video([])]))).0 == nil)
        #expect(try read(Data(repeating: 0x41, count: 5000)).0 == nil)
        #expect(try read(Data()).0 == nil)
        #expect(try read(Data(Insta360Stub.jpegStub)).0 == nil)
    }

    @Test("lists the top-level boxes, stopping at a bare trailer")
    func topLevelBoxes() throws {
        let file = DJIOSVStub.osvFile()
        let boxes = try SphericalVideoMetadataReader.topLevelBoxes(RecordingByteSource(file))
        #expect(boxes.map(\.type) == ["ftyp", "mdat", "moov", "camd"])
        #expect(boxes[0].offset == 0 && boxes[0].headerLength == 8)
        #expect(boxes.last?.size.map { $0 + boxes.last!.offset } == Int64(file.count))

        let x3 = Insta360Stub.x3Video()
        #expect(try SphericalVideoMetadataReader.topLevelBoxes(RecordingByteSource(x3)).map(\.type) == ["ftyp", "mdat", "moov"])
        let large = Data(M.ftyp + M.largeBox("mdat", M.zeros(100)))
        let largeBoxes = try SphericalVideoMetadataReader.topLevelBoxes(RecordingByteSource(large))
        #expect(largeBoxes.count == 2 && largeBoxes[1].headerLength == 16 && largeBoxes[1].size == 116)
    }

    // MARK: - Injection

    @Test("injects st3d and sv3d after hvcC, fixes the parent sizes and leaves the media data alone")
    func inject() throws {
        let clap = M.box("clap", M.zeros(32))
        let track = M.videoTrack([clap], width: 7680, height: 3840, config: M.hvcC(), trackID: 1, handlerType: "vide")
        let file = M.file(M.moov([M.audioTrack(trackID: 2, handlerType: "soun"), track]), moovAtEnd: true)
        let bounds = EquirectBounds.full

        let injected = try SphericalVideoMetadataWriter.injecting(into: file, bounds: bounds, stereo: .mono, tool: "Example Tool")
        // The bytes before moov are untouched, mdat included
        let moovOffset = try #require(try SphericalVideoMetadataReader.topLevelBoxes(RecordingByteSource(file)).first { $0.type == "moov" }?.offset)
        #expect(injected.prefix(Int(moovOffset)) == file.prefix(Int(moovOffset)))
        let addedLength = injected.count - file.count
        #expect(addedLength == SphericalVideoMetadataWriter.st3dBox(stereo: .mono).count + SphericalVideoMetadataWriter.sv3dBox(bounds: bounds, tool: "Example Tool").count)

        // It reads back, and every box on the path grew by the same amount
        let metadata = try #require(read(injected).0)
        #expect(metadata.stereo == .mono && metadata.projection == .equirectangular(.full))
        let before = try SphericalVideoMetadataReader.topLevelBoxes(RecordingByteSource(file))
        let after = try SphericalVideoMetadataReader.topLevelBoxes(RecordingByteSource(injected))
        #expect(after.map(\.type) == before.map(\.type))
        #expect(zip(before, after).allSatisfy { $0.type != "moov" ? $0.size == $1.size : $1.size == $0.size! + Int64(addedLength) })

        // The new boxes sit after hvcC and before clap, as the RFC asks
        let range = try #require(injected.range(of: Data("hvcC".utf8)))
        let st3d = try #require(injected.range(of: Data("st3d".utf8)))
        let clapRange = try #require(injected.range(of: Data("clap".utf8)))
        #expect(range.lowerBound < st3d.lowerBound && st3d.lowerBound < clapRange.lowerBound)
    }

    @Test("the moov box alone rewrites to the bytes the whole-file injection writes, for a caller who rewrites a file in place")
    func injectMoovOnly() throws {
        let track = M.videoTrack([M.box("pasp", M.zeros(8))], width: 7680, height: 3840, config: M.hvcC(), trackID: 1, handlerType: "vide")
        let file = M.file(M.moov([track]), moovAtEnd: true)
        let boxes = try SphericalVideoMetadataReader.topLevelBoxes(RecordingByteSource(file))
        let moov = try SphericalVideoMetadataWriter.rewritableMoov(in: boxes, fileLength: Int64(file.count))
        #expect(moov.type == "moov")
        let end = Int(moov.offset + moov.size!)
        let rewritten = try SphericalVideoMetadataWriter.injecting(intoMoovBox: file.subdata(in: Int(moov.offset)..<end), bounds: .full, stereo: .mono, tool: "Example Tool")
        let whole = try SphericalVideoMetadataWriter.injecting(into: file, bounds: .full, stereo: .mono, tool: "Example Tool")
        #expect(file.prefix(Int(moov.offset)) + rewritten + file.suffix(from: end) == whole)

        let streaming = M.file(M.moov([track]), moovAtEnd: false)
        #expect(throws: SphericalMetadataWriteError.moovBeforeMediaData) {
            try SphericalVideoMetadataWriter.rewritableMoov(in: SphericalVideoMetadataReader.topLevelBoxes(RecordingByteSource(streaming)), fileLength: Int64(streaming.count))
        }
    }

    @Test("refuses a file whose moov is before its media data, one that already carries sv3d, or one without a video entry")
    func injectRefusals() throws {
        let track = M.videoTrack([], width: 1920, height: 960, config: M.hvcC(), trackID: 1, handlerType: "vide")
        let streaming = M.file(M.moov([track]), moovAtEnd: false)
        #expect(throws: SphericalMetadataWriteError.moovBeforeMediaData) {
            try SphericalVideoMetadataWriter.injecting(into: streaming, bounds: .full, stereo: .mono, tool: "Example Tool")
        }
        let tagged = M.file(M.moov([M.videoTrack([M.sv3dEquirectangular()], width: 1920, height: 960, config: M.hvcC(), trackID: 1, handlerType: "vide")]), moovAtEnd: true)
        #expect(throws: SphericalMetadataWriteError.alreadyTagged) {
            try SphericalVideoMetadataWriter.injecting(into: tagged, bounds: .full, stereo: .mono, tool: "Example Tool")
        }
        let audioOnly = M.file(M.moov([M.audioTrack(trackID: 1, handlerType: "soun")]), moovAtEnd: true)
        #expect(throws: SphericalMetadataWriteError.noVisualSampleEntry) {
            try SphericalVideoMetadataWriter.injecting(into: audioOnly, bounds: .full, stereo: .mono, tool: "Example Tool")
        }
    }

    @Test("the boxes it writes are the RFC's, the bounds in 0.32 fixed point")
    func boxes() throws {
        let st3d = SphericalVideoMetadataWriter.st3dBox(stereo: .mono)
        #expect(Array(st3d) == M.st3d(stereoMode: 0))
        let sv3d = SphericalVideoMetadataWriter.sv3dBox(bounds: EquirectBounds(declaredTop: 0, bottom: 0, left: 0.25, right: 0.25), tool: "Example Tool")
        let data = Data(M.file(M.moov([M.videoTrack([Array(st3d), Array(sv3d)], width: 10, height: 10, config: M.hvcC(), trackID: 1, handlerType: "vide")])))
        let metadata = try #require(read(data).0)
        #expect(metadata.projection == .equirectangular(EquirectBounds(declaredTop: 0, bottom: 0, left: 0.25, right: 0.25)))
        #expect(sv3d.range(of: Data("Example Tool".utf8)) != nil)
    }
}
