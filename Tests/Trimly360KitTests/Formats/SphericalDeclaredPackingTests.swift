//
//  SphericalDeclaredPackingTests.swift
//  Trimly360KitTests
//
//  A projection the format description declares stands in for the sv3d boxes
//  only for a mono picture: a frame-packed stereo file (side by side, over
//  under) would be unwrapped as one sphere.
//

import TrimlyMediaKitTestSupport
@_spi(Trimly360Kit) import TrimlyMediaKit
import CoreMedia
import Foundation
import Testing
@testable import Trimly360Kit

@Suite("Declared projection and view packing")
struct SphericalDeclaredPackingTests {
    private static let projections: [DeclaredProjection?] = [nil, .rectilinear, .equirectangular, .halfEquirectangular, .other]
    private static let packings: [DeclaredViewPacking?] = [nil, .sideBySide, .overUnder, .other]

    @Test("the decision table: only a mono declared sphere stands in for the boxes; a packed one is not a layout")
    func decisionTable() {
        for projection in Self.projections {
            for packing in Self.packings {
                let decision = SphericalProbe.declaredStitch(projection: projection, viewPacking: packing)
                let comment = Comment(rawValue: "\(String(describing: projection)) / \(String(describing: packing))")
                switch (projection, packing) {
                case (.equirectangular, nil):
                    #expect(decision == .layout(.equirectangular(.full)), comment)
                case (.halfEquirectangular, nil):
                    #expect(decision == .layout(.equirectangular(.frontHalf)), comment)
                case (.equirectangular, _), (.halfEquirectangular, _):
                    #expect(decision == .unsupportedStereo, comment)
                default:
                    #expect(decision == .undeclared, comment)
                }
            }
        }
    }

    @Test("the probe gives a packed declared sphere no layout, even when its boxes say mono equirectangular")
    func probeRefusesPackedSphere() throws {
        let tracks = [SphericalVideoTrack(id: 1, width: 4096, height: 2048)]
        let monoBoxes = MP4Fixture.file(MP4Fixture.moov([
            MP4Fixture.videoTrack([MP4Fixture.sv3dEquirectangular()], width: 4096, height: 2048, trackID: 1, handlerType: "vide"),
        ]))
        func layout(_ projection: DeclaredProjection?, _ packing: DeclaredViewPacking?) throws -> SphericalLayout? {
            try SphericalProbeRequest(
                pathExtension: "mov", videoTracks: tracks, declaredProjection: projection, declaredViewPacking: packing
            ).inspect(reading: MediaDataSource(monoBoxes)).layout
        }
        #expect(try layout(.equirectangular, nil) == .equirectangular(.full))
        #expect(try layout(.equirectangular, .sideBySide) == nil)
        #expect(try layout(.halfEquirectangular, .overUnder) == nil)
        #expect(try layout(.equirectangular, .other) == nil)
        // Undeclared projections still fall to the boxes, which are mono here.
        #expect(try layout(nil, nil) == .equirectangular(.full))
    }

    @Test("a request carries the packing: it decides the declared layout and the cache key")
    func requestCarriesPacking() throws {
        let tracks = [SphericalVideoTrack(id: 1, width: 4096, height: 2048)]
        let mono = SphericalProbeRequest(pathExtension: "mp4", videoTracks: tracks, declaredProjection: .equirectangular)
        let packed = SphericalProbeRequest(
            pathExtension: "mp4", videoTracks: tracks, declaredProjection: .equirectangular, declaredViewPacking: .sideBySide
        )
        #expect(mono.declaredLayout == .equirectangular(.full))
        #expect(packed.declaredLayout == nil)
        #expect(mono != packed)
        // A record cached before the packing was read decodes with none.
        let old = Data(#"{"pathExtension":"mp4","videoTracks":[{"id":1,"width":4096,"height":2048}],"declaredProjection":"equirectangular"}"#.utf8)
        let decoded = try JSONDecoder().decode(SphericalProbeRequest.self, from: old)
        #expect(decoded == mono)
        #expect(try JSONDecoder().decode(SphericalProbeRequest.self, from: JSONEncoder().encode(packed)) == packed)
    }

    @Test("the packing is read from the format description's extension")
    func readsFormatDescription() throws {
        func format(_ packing: CFString?) throws -> CMFormatDescription {
            var extensions: [CFString: Any] = [
                kCMFormatDescriptionExtension_ProjectionKind: kCMFormatDescriptionProjectionKind_Equirectangular,
            ]
            if let packing { extensions[kCMFormatDescriptionExtension_ViewPackingKind] = packing }
            var description: CMVideoFormatDescription?
            let status = CMVideoFormatDescriptionCreate(
                allocator: kCFAllocatorDefault, codecType: kCMVideoCodecType_HEVC, width: 4096, height: 2048,
                extensions: extensions as CFDictionary, formatDescriptionOut: &description
            )
            #expect(status == noErr)
            return try #require(description)
        }
        #expect(SphericalAssetProbe.declaredViewPacking(of: try format(nil)) == nil)
        #expect(SphericalAssetProbe.declaredViewPacking(of: try format(kCMFormatDescriptionViewPackingKind_SideBySide)) == .sideBySide)
        #expect(SphericalAssetProbe.declaredViewPacking(of: try format(kCMFormatDescriptionViewPackingKind_OverUnder)) == .overUnder)
        #expect(SphericalAssetProbe.declaredViewPacking(of: try format("SomethingNew" as CFString)) == .other)
    }
}
