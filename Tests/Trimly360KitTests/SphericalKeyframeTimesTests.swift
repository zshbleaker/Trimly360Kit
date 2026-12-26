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
}
