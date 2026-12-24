//
//  StoredEncodingTests.swift
//  Trimly360KitTests
//
//  Callers store layouts and requests, so their encoded form is a promise: the
//  keys and the numbers of each layout byte for byte, and the older forms that
//  still decode.
//

import Foundation
import Testing
@testable import Trimly360Kit

@Suite("Stored encodings")
struct StoredEncodingTests {
    private func json(_ value: some Encodable) throws -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        return String(decoding: try encoder.encode(value), as: UTF8.self)
    }

    private func layout(_ json: String) throws -> SphericalLayout {
        try JSONDecoder().decode(SphericalLayout.self, from: Data(json.utf8))
    }

    private static let goProTracks = [
        SphericalProbe.VideoTrack(id: 1, width: 4096, height: 1344), SphericalProbe.VideoTrack(id: 6, width: 4096, height: 1344),
    ]
    private static let levelledGoPro = SphericalLayout.goProEAC(
        GoProEACGeometry(trackWidth: 4096, trackHeight: 1344, startDown: Vec3(0, -0.6, 0.8)),
        faceTracks: FaceTrackPair(first: 1, second: 6)
    )

    @Test("each kind of layout encodes to these bytes, and they decode to it")
    func layouts() throws {
        let lens = #""fx":2237.76,"fy":2237.76,"k1":0.39,"k2":1.28,"k3":-3.94,"k4":0,"k5":0,"p1":0,"p2":0,"pitch":0,"roll":90,"xi":1.948,"yaw":0"#
        let sideBySide = try #require(try SphericalProbeRequest(
            pathExtension: "insv", videoTracks: [.init(id: 1, width: 5760, height: 2880)]
        ).inspect(reading: SphericalDataSource(Data())).layout)
        let expected: [(SphericalLayout, String)] = [
            (sideBySide, #"{"dualFisheye":{"_0":{"sideBySide":{"trackID":1}},"_1":{"areaHeight":2880,"areaWidth":2880,"blendEnd":95,"blendStart":85,"#
                + #""downBody":[1,0,0],"gravity":"none","lenses":[{"cx":1440,"cy":1440,"# + lens + #"},{"cx":4320,"cy":1440,"# + lens
                + #"}],"maxTheta":100,"model":"mei","source":"nominal"}}}"#),
            (Self.levelledGoPro, #"{"goProEAC":{"_0":{"startDown":[0,-0.6,0.8],"trackHeight":1344,"trackWidth":4096},"faceTracks":{"first":1,"second":6}}}"#),
            (.equirectangular(.frontHalf), #"{"equirectangular":{"_0":{"bottom":0,"left":0.25,"right":0.25,"top":0}}}"#),
        ]
        for (layout, stored) in expected {
            #expect(try json(layout) == stored)
            #expect(try self.layout(stored) == layout)
        }
    }

    @Test("a GoPro layout stored with a whole gravity timeline starts at its first sample")
    func olderGoProLayout() throws {
        let stored = #"{"goProEAC":{"_0":{"gravity":{"samples":[{"down":[0,-0.6,0.8],"time":0},{"down":[1,0,0],"time":1}]},"#
            + #""trackHeight":1344,"trackWidth":4096},"faceTracks":{"first":1,"second":6}}}"#
        #expect(try layout(stored) == Self.levelledGoPro)
    }

    @Test("a request encodes to these bytes; one stored without a packing is mono")
    func requests() throws {
        let raw = SphericalProbeRequest(pathExtension: "360", videoTracks: Self.goProTracks)
        #expect(try json(raw) == #"{"pathExtension":"360","videoTracks":[{"height":1344,"id":1,"width":4096},{"height":1344,"id":6,"width":4096}]}"#)
        let declared = #"{"declaredProjection":"equirectangular","pathExtension":"mp4","videoTracks":[{"height":1920,"id":1,"width":3840}]}"#
        let request = try JSONDecoder().decode(SphericalProbeRequest.self, from: Data(declared.utf8))
        #expect(request.declaredViewPacking == nil)
        #expect(request.declaredLayout == .equirectangular(.full))
        #expect(try json(request) == declared)
    }
}
