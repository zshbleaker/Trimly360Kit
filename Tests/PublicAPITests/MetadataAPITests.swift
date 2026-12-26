//
//  MetadataAPITests.swift
//  PublicAPITests
//
//  The readers and the writer a caller can use without probing: metadata tags,
//  the camera behind a file, and the parts of a split recording.
//

import TrimlyMediaKit
import Foundation
import Testing
import Trimly360Kit

struct MetadataAPITests {
    /// Tag a finished file in memory, then move its tags to an untagged copy.
    @Test func tagsAreWrittenAndCarriedOver() throws {
        let flat = SyntheticMP4.file()
        let boxes = try MP4Container.topLevelBoxes(MediaDataSource(flat))
        #expect(boxes.map(\.type) == ["ftyp", "mdat", "moov"])
        #expect(boxes.map(\.headerLength) == [8, 8, 8])
        let moov = try MP4Container.rewritableMoov(in: boxes, fileLength: Int64(flat.count))
        let head = flat.prefix(Int(moov.offset))
        let old = Data(flat.suffix(from: Int(moov.offset)))
        #expect(moov.size == Int64(old.count))

        let tagged = try head + SphericalVideoMetadataWriter.injecting(intoMoovBox: old, bounds: .full, stereo: .mono, tool: "Example")
        let metadata = try #require(try SphericalVideoMetadataReader.read(MediaDataSource(tagged)))
        #expect(metadata.projection == .equirectangular(.full) && metadata.stereo == .mono)

        let tags = try SphericalVideoMetadataReader.readTags(MediaDataSource(tagged))
        #expect(tags.stereo == SphericalVideoMetadataWriter.st3dBox(stereo: .mono))
        #expect(tags.projection != nil && tags.legacy == nil)
        let kept = SphericalVideoTags(stereo: tags.stereo, projection: tags.projection)
        #expect(try head + SphericalVideoMetadataWriter.restoring(kept, toMoovBox: old) == tagged)
        let uuid = Data([0,0,0,24, 117,117,105,100, 255,204,130,99,248,85,74,147,136,20,88,122,2,82,31,221])
        let all = SphericalVideoTags(stereo: tags.stereo, projection: tags.projection, legacy: uuid)
        let restored = try #require(try SphericalVideoMetadataWriter.restoringMissing(all, toMoovBox: old))
        #expect(try SphericalVideoMetadataWriter.restoringMissing(all, toMoovBox: restored) == nil)
    }

    @Test func aFileThatCannotBeTagged() {
        #expect(throws: MP4WriteError.noMoov) {
            _ = try MP4Container.rewritableMoov(in: [], fileLength: 0)
        }
        #expect(throws: MP4WriteError.malformed) {
            _ = try SphericalVideoMetadataWriter.injecting(intoMoovBox: Data(), bounds: .full, stereo: .mono, tool: "")
        }
    }

    @Test func aFileWithoutCameraMetadata() throws {
        let source = MediaDataSource(SyntheticMP4.file())
        let dji = try DJIColorProfile.recording(source)
        #expect(dji.body == nil && dji.color?.curve == nil && dji.color?.camera == nil)
        let insta360 = try Insta360ColorProfile.recording(source)
        #expect(insta360.body == nil && insta360.color?.camera == nil)
        let goPro = GoProColorProfile.recording(settings: Data())
        #expect(goPro.body == nil && goPro.color?.curve == nil && goPro.color?.camera == nil)
        let edges = try DJIRecordingEdges.read(source)
        #expect(edges.map { $0.continues(with: $0) } == nil)
    }

    @Test func aGoProKnownByItsCameraID() throws {
        let body = try #require(CameraBody(goProCameraID: Data(1...16)))
        #expect(body.maker == .goPro && body.serial.hasPrefix("CAME-") && body.model == nil)
        #expect(CameraBody(goProCameraID: Data(count: 16)) == nil)
    }
}
