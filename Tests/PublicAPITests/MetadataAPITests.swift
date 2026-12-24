//
//  MetadataAPITests.swift
//  PublicAPITests
//
//  The readers and the writer a caller can use without probing: metadata tags,
//  the camera behind a file, and the parts of a split recording.
//

import Foundation
import Testing
import Trimly360Kit

struct MetadataAPITests {
    /// Tag a finished file in memory, then move its tags to an untagged copy.
    @Test func tagsAreWrittenAndCarriedOver() throws {
        let flat = SyntheticMP4.file()
        let boxes = try SphericalVideoMetadataReader.topLevelBoxes(SphericalDataSource(flat))
        #expect(boxes.map(\.type) == ["ftyp", "mdat", "moov"])
        #expect(boxes.map(\.headerLength) == [8, 8, 8])
        let moov = try SphericalVideoMetadataWriter.rewritableMoov(in: boxes, fileLength: Int64(flat.count))
        let head = flat.prefix(Int(moov.offset))
        let old = Data(flat.suffix(from: Int(moov.offset)))
        #expect(moov.size == Int64(old.count))

        let tagged = try head + SphericalVideoMetadataWriter.injecting(intoMoovBox: old, bounds: .full, stereo: .mono, tool: "Example")
        let metadata = try #require(try SphericalVideoMetadataReader.read(SphericalDataSource(tagged)))
        #expect(metadata.projection == .equirectangular(.full) && metadata.stereo == .mono)

        let tags = try SphericalVideoMetadataReader.readTags(SphericalDataSource(tagged))
        #expect(tags.stereo == SphericalVideoMetadataWriter.st3dBox(stereo: .mono))
        #expect(tags.projection != nil && tags.legacy == nil)
        let kept = SphericalVideoTags(stereo: tags.stereo, projection: tags.projection)
        #expect(try head + SphericalVideoMetadataWriter.restoring(kept, toMoovBox: old) == tagged)
    }

    @Test func aFileThatCannotBeTagged() {
        #expect(throws: SphericalMetadataWriteError.noMoov) {
            _ = try SphericalVideoMetadataWriter.rewritableMoov(in: [], fileLength: 0)
        }
        #expect(throws: SphericalMetadataWriteError.malformed) {
            _ = try SphericalVideoMetadataWriter.injecting(intoMoovBox: Data(), bounds: .full, stereo: .mono, tool: "")
        }
    }

    @Test func aFileWithoutCameraMetadata() throws {
        let source = SphericalDataSource(SyntheticMP4.file())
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
