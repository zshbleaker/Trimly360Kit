/// The idle window for a preview with or without a display link.
nonisolated struct SphericalRefreshClockPolicy: Sendable {
    enum Verdict: Equatable, Sendable {
        case keepRunning
        case stop
    }

    /// How long a surface that has drawn waits with nothing to do before the
    /// timer stops: the editor's 30 ticks at 60 Hz, kept as a time so a 120 Hz
    /// screen waits as long.
    static let idleSeconds = 0.5
    /// The same before anything has been drawn: the first frame of a long GOP
    /// or a slow disk may take a while, and a timer that gave up first would
    /// leave the picture black until something woke it.
    static let firstDrawGraceSeconds = 4.0

    let framesPerSecond: Int
    private var idleTicks = 0
    private var hasBeenActive = false

    init(framesPerSecond: Int) {
        self.framesPerSecond = min(max(framesPerSecond, 30), 120)
    }

    static var displayLink: Self {
        var policy = Self(framesPerSecond: 60)
        policy.hasBeenActive = true
        return policy
    }

    /// Seconds between refreshes.
    var interval: Double { 1 / Double(framesPerSecond) }

    /// One refresh happened; `active` is what the presenter reported (it drew,
    /// is drawing, or the player runs).
    mutating func tick(active: Bool) -> Verdict {
        if active {
            hasBeenActive = true
            idleTicks = 0
            return .keepRunning
        }
        idleTicks += 1
        let limitSeconds = hasBeenActive ? Self.idleSeconds : Self.firstDrawGraceSeconds
        return idleTicks >= Int((limitSeconds * Double(framesPerSecond)).rounded(.up)) ? .stop : .keepRunning
    }

    /// Something that can produce a frame happened: count idle ticks afresh.
    mutating func wake() {
        idleTicks = 0
    }
}
