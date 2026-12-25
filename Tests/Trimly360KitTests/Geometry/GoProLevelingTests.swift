import TrimlyMediaKitTestSupport
@_spi(Trimly360Kit) import TrimlyMediaKit
import Foundation
import Testing
@testable import Trimly360Kit

@Suite("GoPro gravity leveling")
struct GoProLevelingTests {
    @Test("missing telemetry uses nominal axes; vertical lenses and invalid samples stay finite")
    func fallbackAndPoles() throws {
        let geometry = GoProEACGeometry(trackWidth: 4096, trackHeight: 1344)
        #expect(geometry.viewToCamera == GoProEACGeometry.nominalViewToCamera)
        let empty = GoProGravityTimeline(samples: [.init(time: 0, down: .zero), .init(time: .nan, down: Vec3(0, -1, 0))])
        #expect(empty.viewToCamera(at: 0) == nil)
        for down in [Vec3(0, 0, 1), Vec3(0, 0, -1)] {
            let timeline = GoProGravityTimeline(samples: [.init(time: 1, down: down)])
            for time in [-1.0, 1, 99, .nan] {
                let rotation = try #require(timeline.viewToCamera(at: time))
                #expect(Approx.equal(rotation.determinant, -1, tolerance: 1e-9))
                #expect(rotation.apply(Vec3(0, 1, 0)) == down)
            }
        }
    }

    @Test("a levelled layout round-trips; it holds nothing that changes over time")
    func layoutRoundTrips() throws {
        let layout = try #require(try SphericalProbeRequest(pathExtension: "360", videoTracks: [.init(id: 1, width: 4096, height: 1344), .init(id: 6, width: 4096, height: 1344)])
            .inspect(reading: MediaDataSource(GoProStub.fileWithGravity())).layout)
        let decoded = try JSONDecoder().decode(SphericalLayout.self, from: JSONEncoder().encode(layout))
        #expect(decoded == layout)
    }
}
