import Testing
@testable import Trimly360Kit

struct SphericalRefreshClockTests {
    typealias Clock = SphericalRefreshClockPolicy

    /// The verdicts of `count` refreshes in a row that all report `active`.
    private func ticks(_ clock: inout Clock, active: Bool, _ count: Int) -> [Clock.Verdict] {
        (0..<count).map { _ in clock.tick(active: active) }
    }

    @Test func displayLinkParksAfterThirtyTicks() {
        var clock = Clock.displayLink
        #expect(ticks(&clock, active: false, 29).allSatisfy { $0 == .keepRunning })
        #expect(clock.tick(active: false) == .stop)
    }


    @Test("a playing or drawing surface never idles")
    func activeKeepsRunning() {
        var clock = Clock(framesPerSecond: 60)
        let verdicts = ticks(&clock, active: true, 1000)
        #expect(verdicts.allSatisfy { $0 == .keepRunning })
    }

    @Test("a surface that has drawn stops after half a second of nothing")
    func idlesAfterDrawing() {
        var clock = Clock(framesPerSecond: 60)
        _ = ticks(&clock, active: true, 1)
        let verdicts = ticks(&clock, active: false, 30)
        #expect(verdicts.dropLast().allSatisfy { $0 == .keepRunning })
        #expect(verdicts.last == .stop)
    }

    @Test("the idle window is a time, not a tick count: 120 Hz waits twice as many refreshes")
    func idleWindowIsTime() {
        var clock = Clock(framesPerSecond: 120)
        _ = ticks(&clock, active: true, 1)
        let verdicts = ticks(&clock, active: false, 60)
        #expect(verdicts.dropLast().allSatisfy { $0 == .keepRunning })
        #expect(verdicts.last == .stop)
    }

    @Test("before anything has drawn the first frame gets a longer grace, so a slow open is not abandoned")
    func graceBeforeFirstDraw() {
        var clock = Clock(framesPerSecond: 60)
        let verdicts = ticks(&clock, active: false, 240)
        #expect(verdicts.dropLast().allSatisfy { $0 == .keepRunning })
        #expect(verdicts.last == .stop)
    }

    @Test("a wake-up restarts the count")
    func wakeRestarts() {
        var clock = Clock(framesPerSecond: 60)
        _ = ticks(&clock, active: true, 1)
        _ = ticks(&clock, active: false, 29)
        clock.wake()
        let verdicts = ticks(&clock, active: false, 30)
        #expect(verdicts.dropLast().allSatisfy { $0 == .keepRunning })
        #expect(verdicts.last == .stop)
    }

    @Test("the screen's rate is clamped to 30…120")
    func clampedRate() {
        #expect(Clock(framesPerSecond: 0).interval == 1.0 / 30)
        #expect(Clock(framesPerSecond: 500).interval == 1.0 / 120)
        #expect(Clock(framesPerSecond: 60).interval == 1.0 / 60)
    }
}
