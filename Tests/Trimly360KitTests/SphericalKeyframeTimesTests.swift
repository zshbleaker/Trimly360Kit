import AVFoundation
import Testing
import Trimly360Kit

struct SphericalKeyframeTimesTests {
    /// An X5 `.insv`'s lens tracks: a key frame every 2.002 s.
    private static let keyframes = stride(from: 0.0, through: 86.086, by: 2.002).map { $0 }

    // MARK: The rule

    @Test func eachTimeMovesToTheNearestKeyframeWithinTheBound() {
        let snapped = SphericalKeyframeTimes.snapped([0.73, 2.19, 3.65, 5.11], keyframes: Self.keyframes, within: 0.73)
        // 5.11 is 1.106 s from 4.004 and 0.896 s from 6.006: outside the bound.
        #expect(snapped == [Self.keyframes[0], Self.keyframes[1], Self.keyframes[2], 5.11])
    }

    @Test func aTimeWithNoKeyframeInsideTheBoundStaysPut() {
        let snapped = SphericalKeyframeTimes.snapped([1.0, 3.0], keyframes: Self.keyframes, within: 0.5)
        #expect(snapped == [1.0, 3.0])
    }

    @Test func anUnboundedSnapAlwaysLandsOnAKeyframe() {
        let times = (0..<60).map { Double($0) * 1.4587 + 0.729 }
        let snapped = SphericalKeyframeTimes.snapped(times, keyframes: Self.keyframes, within: .infinity)
        #expect(snapped.allSatisfy { Self.keyframes.contains($0) })
        #expect(snapped == snapped.sorted())
    }

    @Test func noKeyframesLeavesEveryTime() {
        #expect(SphericalKeyframeTimes.snapped([1, 2], keyframes: [], within: .infinity) == [1, 2])
    }

    @Test(arguments: [false, true]) func preparedResolverUsesThePresentedWindow(reorder: Bool) async throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("delay-\(UUID()).mov")
        defer { try? FileManager.default.removeItem(at: url) }
        let texture = RGBATexture(rgba: Array(repeating: 120, count: 64 * 64 * 4), width: 64, height: 64)
        try await SphericalPatternMovie.write(
            [texture], frameCounts: [20], keyFrameInterval: 12, delayFrames: 15, allowReordering: reorder, to: url
        )
        let asset = SphericalPatternMovie.asset(at: url)
        let track = try #require(try await asset.loadTracks(withMediaType: .video).first)
        let cursor = try #require(track.makeSampleCursorAtFirstSampleInDecodeOrder())
        var sync: [CMTime] = []
        repeat {
            if cursor.currentSampleSyncInfo.sampleIsFullSync.boolValue { sync.append(cursor.presentationTimeStamp) }
        } while cursor.stepInDecodeOrder(byCount: 1) == 1
        try #require(sync.count >= 2)
        // The encoder may place the second sync one frame earlier with B frames.
        let interval = sync[1] - sync[0]
        if !reorder { #expect(interval == CMTime(value: 12, timescale: 30)) }
        let resolve = try #require(await SphericalKeyframeTimes.prepareResolver(track: track, maximumOffset: .infinity))
        #expect(resolve(CMTime(value: 33, timescale: 60)) == CMTime(value: 31, timescale: 60))
        #expect(resolve(CMTime(value: 57, timescale: 60)) == CMTime(value: 31, timescale: 60) + interval)
        #expect(resolve(.zero) == .zero)
        let end = try await track.load(.timeRange).end
        #expect(resolve(end) == end)
        let close = try #require(await SphericalKeyframeTimes.prepareResolver(track: track, maximumOffset: 0.01))
        let request = CMTime(value: 33, timescale: 60)
        #expect(close(request) == request)
        #expect(await SphericalKeyframeTimes.prepareResolver(track: track, maximumOffset: 0) == nil)
    }
}
