//
//  SphericalFrameQueue.swift
//  Trimly360Kit
//
//  The frames a player has composed and not shown yet, by composition time —
//  the pure half of `SphericalPreviewFrames`.
//
//  AVPlayer asks a compositor for frames well before it shows them (measured on
//  a Mac: a median 0.23 s, p95 0.32 s ahead, in bursts). A 360° preview that
//  turned the view inside the compositor would show every drag that much late.
//  So the preview keeps the lens frames from the request until the display shows that time
//  and stitches them there, through the view the finger holds *then*; this
//  queue is where they wait.
//
//  Three rules keep it small and right:
//  - a frame composed again for a time replaces the one it had, so a lookup
//    always reads the newest composition of that time (a seek, a new colour);
//  - the display reaching a time — whether or not a frame was kept for it —
//    drops what playback has passed (behind it, in the direction it last
//    moved) and whatever is too far away to be its look-ahead (left over
//    from before a seek);
//  - over its budget (`SphericalPreviewBudget`, set by the box per frame
//    shape) it gives up the frames farthest from the time on screen.
//

import Foundation

nonisolated struct SphericalFrameQueue<Payload> {
    nonisolated struct Entry {
        /// Grows with every `put`: a frame composed again is a new entry.
        let sequence: Int
        /// Composition time.
        let seconds: Double
        let cost: Int
        let payload: Payload
    }

    /// Two times closer than this are the same frame (half a frame at 120 fps).
    static var matchTolerance: Double { 0.004 }
    /// Media seconds around the frame on screen that can still be its
    /// look-ahead at 1×; it scales with the rate.
    static var reach: Double { 1.0 }

    private(set) var maximumCount: Int
    private(set) var maximumCost: Int
    /// In arrival order.
    private(set) var entries: [Entry] = []
    private var nextSequence = 0
    /// The time last shown, and the direction playback last moved in.
    private var shown: Double?
    private var direction = 1.0

    init(maximumCount: Int = 64, maximumCost: Int = 1 << 30) {
        self.maximumCount = max(1, maximumCount)
        self.maximumCost = max(0, maximumCost)
    }

    /// New limits (`SphericalPreviewBudget`), applied at once.
    mutating func limit(count: Int, cost: Int) {
        maximumCount = max(1, count)
        maximumCost = max(0, cost)
        trim()
    }

    var isEmpty: Bool { entries.isEmpty }
    var totalCost: Int { entries.reduce(0) { $0 + $1.cost } }

    /// A frame composed for `seconds`. It replaces one already held for that
    /// time.
    mutating func put(_ payload: Payload, at seconds: Double, cost: Int) {
        guard seconds.isFinite else { return }
        entries.removeAll { abs($0.seconds - seconds) <= Self.matchTolerance }
        entries.append(Entry(sequence: nextSequence, seconds: seconds, cost: max(0, cost), payload: payload))
        nextSequence += 1
        trim()
    }

    /// The frame for `seconds`, now on screen, with the player moving at
    /// `rate` (0 paused). Nil when no frame was kept for that time.
    ///
    /// Found or not, the display is at `seconds` now: what it went past goes,
    /// and the budget measures distance from here. A miss that moved nothing
    /// would wedge the queue (`SphericalFrameQueueTests.passedFramesDoNotWedge`):
    /// frames the display passed without showing would stay nearest the stale
    /// anchor, so at the budget every frame composed ahead would be evicted by
    /// the next one before the display reached it, and the picture would freeze
    /// while the player plays on.
    mutating func take(at seconds: Double, rate: Double) -> Entry? {
        guard seconds.isFinite else { return nil }
        var found: Entry?
        for entry in entries where abs(entry.seconds - seconds) <= Self.matchTolerance {
            if let best = found, abs(best.seconds - seconds) <= abs(entry.seconds - seconds) { continue }
            found = entry
        }
        if rate.isFinite, rate != 0 { direction = rate > 0 ? 1 : -1 }
        let anchor = found?.seconds ?? seconds
        shown = anchor
        let reach = Self.reach * max(1, rate.isFinite ? abs(rate) : 1)
        let direction = direction
        entries.removeAll { entry in
            guard entry.sequence != found?.sequence else { return false }
            let ahead = (entry.seconds - anchor) * direction
            return ahead < 0 || ahead > reach
        }
        return found
    }

    /// The frame composed last.
    var newest: Entry? { entries.last }

    mutating func removeAll() {
        entries.removeAll()
        shown = nil
    }

    /// Over budget: the frame farthest from the one on screen goes — before
    /// anything was shown, the oldest — and never the one that just arrived.
    private mutating func trim() {
        while entries.count > 1, entries.count > maximumCount || totalCost > maximumCost {
            let candidates = entries.indices.dropLast()
            let index: Int
            if let shown {
                index = candidates.max { abs(entries[$0].seconds - shown) < abs(entries[$1].seconds - shown) } ?? 0
            } else {
                index = 0
            }
            entries.remove(at: index)
        }
    }
}
