import CoreMedia
import Testing
@testable import TrimlyMediaKit

struct VideoTrackTimingTests {
    private static let ntsc = CMTime(value: 1001, timescale: 30000)

    // MARK: - The rule

    @Test func constantRateKeepsTheExactMinimum() {
        let duration = VideoTrackTiming.frameDuration(
            shortest: Self.ntsc, rate: 29.97003, samples: []
        )
        #expect(duration == Self.ntsc)
    }

    /// An X5 sphere trimmed between frames starts with a 10 ms
    /// sample, then 1001/30000.
    @Test func shortFirstSampleTakesTheCommonSampleDuration() {
        let samples = [CMTime(value: 300, timescale: 30000)] + Array(repeating: Self.ntsc, count: 7)
        let duration = VideoTrackTiming.frameDuration(
            shortest: CMTime(value: 300, timescale: 30000),
            rate: 30.144495,
            samples: samples
        )
        #expect(duration == Self.ntsc)
    }

    /// A composition track has no sample cursor: the average rate is all there
    /// is, and it is near the real one, where the sliver is 3× off.
    @Test func shortFirstSampleWithoutATableFallsBackToTheAverageRate() throws {
        let duration = try #require(VideoTrackTiming.frameDuration(
            shortest: CMTime(value: 300, timescale: 30000),
            rate: 30.144495,
            samples: []
        ))
        #expect(abs(duration.seconds - 1 / 30.144495) < 1e-6)
    }

    /// Variable-rate video whose fastest frames are twice the average keeps its
    /// fastest step, as before.
    @Test func variableRateWithinTwiceTheAverageKeepsTheMinimum() {
        let fastest = CMTime(value: 1, timescale: 60)
        let duration = VideoTrackTiming.frameDuration(
            shortest: fastest, rate: 30, samples: []
        )
        #expect(duration == fastest)
    }

    @Test func unknownAverageRateKeepsTheMinimum() {
        let duration = VideoTrackTiming.frameDuration(
            shortest: CMTime(value: 300, timescale: 30000), rate: nil, samples: []
        )
        #expect(duration == CMTime(value: 300, timescale: 30000))
    }

    @Test func invalidMinimumReconstructsFromTheAverageRate() {
        let duration = VideoTrackTiming.frameDuration(
            shortest: .invalid, rate: 29.97, samples: []
        )
        #expect(duration == CMTime(value: 1_000, timescale: 29_970))
    }

    @Test func nothingKnownIsNil() {
        #expect(VideoTrackTiming.frameDuration(
            shortest: nil, rate: nil, samples: []
        ) == nil)
    }
}
