//
//  SphericalPreviewFrames.swift
//  Trimly360Kit
//
//  Why a 360° preview follows the finger: the view is applied when a frame is
//  *shown*, not when it is composed.
//
//  AVPlayer asks a custom compositor for frames a median 0.23 s (p95 0.32 s)
//  before it shows them, in bursts (measured on a Mac). A compositor that
//  stitches through the view it reads at that moment therefore puts every drag on
//  screen a quarter of a second late, and — the reads being bursty — in steps.
//  Laying the drag out on the media clock removes the steps and keeps the delay.
//  No reading of the view inside the compositor can do better; the look-ahead is
//  AVPlayer's, and it has no knob.
//
//  So while a player surface draws the picture itself, the compositor does
//  not stitch at all. It leaves the lens frames of each request here (this is
//  its `SphericalLensFrameReceiver`), with
//  the recipe that draws them, and answers the request with a placeholder.
//  The surface (`SphericalPreviewPresenter`) asks the item's video output
//  which composition time is on screen at each display refresh, takes that
//  time's lens frames from this box and stitches them through the view of
//  that instant — behind the finger by the draw and the next refresh, not by
//  the player's look-ahead, and as often as the display refreshes rather than
//  as often as the video has frames. A paused drag is the same redraw, with
//  no recomposition at all.
//
//  The price is memory: the lens frames of the look-ahead (two 3840² buffers
//  a frame for an 8K camera) live until shown instead of a 1080p picture.
//  `SphericalFrameQueue` bounds it, to the look-ahead at the source's frame
//  rate within a share of this device's memory (`SphericalPreviewBudget`);
//  a source whose look-ahead does not fit is stitched by the compositor, as
//  with no surface. These are independent pixel copies: the decoder's pool
//  surfaces must be released before its preroll can finish.
//
//  And it is only worth paying while the surface draws. A surface stays
//  attached while its window is occluded or minimized on macOS, where its
//  display link stops firing, and frames copied into the queue would be for
//  nobody. So the surface says it is alive at each refresh (`noteRefresh`, and every
//  `take`), and once frames have arrived for `livenessTimeout` without one,
//  `put` declines: the compositor stitches, the frames show on the player
//  layer underneath — never a placeholder nobody draws — until the surface's
//  next refresh, which brings the deferral back with the next request. A
//  surface that parked its link because nothing happened is not stale: the
//  clock starts at the first frame it has not looked at.
//
//  With no surface drawing — tvOS, a surface that is lent to someone else, export,
//  stills — nothing is kept and the compositor stitches. The switch is per request, so a surface coming or going needs no new
//  item: frames composed before it show as they were composed.
//
//  What this rests on, none of it promised by AVFoundation. Each either is checked as the
//  preview runs — and breaking it falls back to the compositor stitching
//  every frame, which needs none of them — or is pinned by a test:
//  1. A deferred request's placeholder comes back from the item's video
//     output recognizably. Measured: as the same buffer, mark included
//     (`SphericalDeferredPreviewTests`). Checked: a placeholder is known by
//     its mark or by identity (`registerPlaceholder`), and a time the
//     compositor deferred coming back as neither (`noteComposedFrame`) stops
//     the deferral for this player — otherwise the surface would hide and
//     leave the black placeholder on the player layer.
//  2. The output hands each frame out once, so only one surface may read it
//     (`isDisplay`).
//  3. The display link fires while the surface is on screen. Checked: the
//     liveness guard (`livenessTimeout`).
//  4. The decoder's pool survives frames held downstream. Not relied on: the
//     lens frames are copied (`SphericalPreviewBufferCopy`).
//  5. The queue still holds a frame when it is shown. Budgeted for
//     (`SphericalPreviewBudget`), and checked: a player that keeps showing
//     placeholders with no lens frames behind them for `missFallbackSeconds`
//     is frozen, not drawing — the compositor stitches until the next item
//     (`noteMissingLensFrames`).
//

import AVFoundation
import CoreVideo
import Foundation

/// The video output a player item needs, so that a preview can ask which composed
/// frame is on screen. Add one to the item before it plays:
///
/// ```swift
/// item.add(SphericalPreviewOutput.make())
/// ```
///
/// Without it the item is drawn by the composition itself, and a drag follows the
/// finger a quarter of a second late.
//
// Its own class, so the surface finds it among whatever else reads the item.
//
// Safety: no stored properties of its own; Swift 6 only requires the inherited
// `Sendable` conformance of `AVPlayerItemVideoOutput` to be restated here.
public nonisolated final class SphericalPreviewOutput: AVPlayerItemVideoOutput, @unchecked Sendable {
    /// An output that hands frames out as the composition finished them. Do not make
    /// one with other pixel buffer attributes: the preview would no longer recognise
    /// its own frames.
    public static func make() -> SphericalPreviewOutput {
        SphericalPreviewOutput(pixelBufferAttributes: nil)
    }
}

/// What a composition and the preview that draws its frames share: one for each
/// player, kept for as long as the player lives.
///
/// Give the same object to
/// ``SphericalComposition/videoComposition(for:layout:liveView:previewFrames:renderSize:configuration:)``
/// and, in a ``SphericalPreviewSource``, to ``SphericalPreviewPresenter``. While the
/// presenter draws, the composition leaves the lens frames here instead of stitching
/// them, so the view is applied when a frame is shown and a drag follows the finger.
/// It holds frames for about a third of a second of playback, within a share of the
/// device's memory: hundreds of megabytes for an 8K recording. Where that does not
/// fit, or something goes wrong, the composition stitches as it does without.
///
/// All members may be used from any thread.
//
// The queue holds non-Sendable `CVPixelBuffer`s, which never leave it except
// through a `take` that the same lock covers.
// Safety: every mutable field below (frame queue, attached surfaces,
// placeholders, premise bookkeeping) is read and written only inside
// `locked { }`, i.e. while `lock` is held; the rest are immutable `let`s.
public nonisolated final class SphericalPreviewFrames: SphericalLensFrameReceiver, @unchecked Sendable {
    /// Lens frames in the queue: this queue's own copies.
    private struct Held {
        let frame: SphericalLensFrames
        /// The GPU copy filling them; `take` waits for it before anyone reads a pixel.
        let copy: SphericalPreviewBufferCopy.Copy
    }

    /// Frames arriving this long without the drawing surface refreshing
    /// (`noteRefresh`, `take`) mean it is not drawing: an occluded or
    /// minimized window's display link. Generous next to a refresh (16 ms):
    /// a main-thread hitch should not flip a frame to the compositor.
    static var livenessTimeout: Double { 0.5 }

    /// Placeholders shown back to back, playing, with no lens frames behind
    /// any of them for this long: the picture is frozen (premise 5). Well past
    /// a queue warming up after a seek.
    static var missFallbackSeconds: Double { 1.0 }

    private let lock = NSLock()
    private let bufferCopy = SphericalPreviewBufferCopy()
    private var queue = SphericalFrameQueue<Held>()
    /// The surfaces attached, oldest first; the newest still alive draws.
    /// More than one is attached while an interface swaps layouts — the
    /// outgoing surface is still in its window as the new one attaches — and
    /// the item's video output hands each frame to whichever asks first, so
    /// only the drawing surface may ask (`isDisplay`). Weak, so a surface that
    /// goes away without saying so stops the deferral with it.
    private var surfaces: [Surface] = []
    private var suspended = false
    private var presenting = false
    private var onModeChange: (@Sendable () -> Void)?
    private let now: @Sendable () -> Double
    /// Nil: this device's (`SphericalPreviewBudget.Memory.device`).
    private let memory: SphericalPreviewBudget.Memory?
    /// The frame shape the queue's budget was decided for, and the decision
    /// (nil: the compositor stitches frames of this shape).
    private var shape: Shape?
    private var budget: SphericalPreviewBudget?
    /// When the first frame the drawing surface has not looked at since its
    /// last refresh arrived; nil when it has looked at every one.
    private var unrefreshedSince: Double?
    /// Whether frames are being declined for want of a refresh (logged once).
    private var lapsed = false
    /// The placeholders the compositor answers deferred requests with, known
    /// by identity should the output drop their mark (premise 1).
    private var placeholders: [CVPixelBuffer] = []
    /// Composition times whose latest request was deferred, newest last.
    private var deferredTimes: [Double] = []
    private var lastStitch: Double?
    private var halves = largeFisheyesHalvedByDefault
    /// The time of the frame stitched last, in seconds, on tvOS, where the
    /// composition draws the preview itself; nil elsewhere. That it moves shows a
    /// player that is still filling its queue before its clock starts.
    public var latestStitchSeconds: Double? { locked { lastStitch } }

    /// A premise this player's preview cannot rely on, once seen broken: the
    /// compositor stitches from then on (until the next item, or for good
    /// if a placeholder came back unrecognizable).
    private var brokenPremise: BrokenPremise?
    /// When the current run of playing misses started (premise 5).
    private var missingSince: Double?

    private enum BrokenPremise {
        case unrecognizedPlaceholder
        case frozen
        case drawFailed

        var lastsForThePlayer: Bool { self == .unrecognizedPlaceholder }
    }

    private struct Shape: Equatable {
        let cost: Int
        let interval: Double?
    }

    private struct Surface {
        weak var owner: AnyObject?
        let drawsWholeSphere: Bool
        let onActivity: @Sendable () -> Void
    }

    /// An empty box. Until a preview is attached the composition stitches.
    public convenience init() {
        self.init(memory: nil)
    }

    /// `now` is a monotonic clock in seconds; `memory` the device's limits
    /// (both for tests).
    init(
        now: @escaping @Sendable () -> Double = { ProcessInfo.processInfo.systemUptime },
        memory: SphericalPreviewBudget.Memory? = nil
    ) {
        self.now = now
        self.memory = memory
    }

    // MARK: - Who draws

    /// Whether the compositor leaves a request's lens frames here instead of
    /// stitching: a surface is attached, and the picture is its to draw.
    var defersToDisplay: Bool {
        locked { defers }
    }

    /// Whether a frame is waiting to be — or being — drawn by the surface.
    var holdsFrames: Bool {
        locked { !queue.isEmpty }
    }

    /// What the queue holds, and the composition times it spans (diagnostics).
    var retainedFrames: (count: Int, bytes: Int, first: Double?, last: Double?) {
        locked {
            let times = queue.entries.map(\.seconds)
            return (times.count, queue.totalCost, times.min(), times.max())
        }
    }

    /// Whether the preview has the frame on screen in hand, so that after a change
    /// of the view ``noteViewChanged()`` is enough. When false, a paused frame has
    /// to be composed again to show the change.
    public internal(set) var isPresenting: Bool {
        get { locked { defers && presenting } }
        set { locked { presenting = newValue } }
    }

    /// Whether `owner` is the surface drawing the picture — the only one that
    /// may take frames from the item's video output.
    func isDisplay(_ owner: AnyObject) -> Bool {
        locked { display === owner }
    }

    /// Whether the drawing surface shows the whole sphere (an immersed
    /// viewer): the compositor's own frames are then equirectangular, marked
    /// (`markWholeSphere`), while anything stops the deferral.
    var showsWholeSphere: Bool {
        locked { wholeSphere }
    }

    /// The bytes frames waiting for the display may take of this device now.
    var memoryCeiling: Int {
        SphericalPreviewBudget.ceiling(memory ?? .device)
    }

    /// `owner` took (or released) the lens frames for the playhead. Only the
    /// active surface can report that it owns those frames.
    func notePresenting(_ presenting: Bool, by owner: AnyObject) {
        locked {
            guard display === owner else { return }
            self.presenting = presenting
        }
    }

    /// `owner` draws the picture from now on, until it detaches or a newer
    /// surface attaches. `onActivity` is called, on any thread, when there is
    /// something new for it to look at: a frame arrived, or the view changed.
    /// `drawsWholeSphere`: it shows the picture all round the viewer, so a
    /// frame the compositor stitches for it must be the whole sphere too.
    func attachDisplay(owner: AnyObject, drawsWholeSphere: Bool = false, onActivity: @escaping @Sendable () -> Void) {
        update {
            surfaces.removeAll { $0.owner == nil || $0.owner === owner }
            surfaces.append(Surface(owner: owner, drawsWholeSphere: drawsWholeSphere, onActivity: onActivity))
        }
    }

    /// `owner` stopped drawing. When it was the one drawing, the newest
    /// surface still attached takes over.
    func detachDisplay(owner: AnyObject) {
        update {
            surfaces.removeAll { $0.owner == nil || $0.owner === owner }
        }
    }

    /// `owner` refreshed: its display link fired (whether or not there was a
    /// new frame). Only the drawing surface's refresh counts.
    func noteRefresh(by owner: AnyObject) {
        let resumed: Bool = locked {
            guard display === owner else { return false }
            return refreshed()
        }
        if resumed { SphericalLog.write(.info, category: .media, "preview.resumed; the surface refreshes again") }
    }

    /// Whether the picture is on another layer for now: the composition then
    /// stitches, whatever is attached.
    public var isSuspended: Bool {
        get { locked { suspended } }
        set { update { suspended = newValue } }
    }

    /// Called, on any thread, when the preview took over the drawing or gave it
    /// back. The frame a paused player holds was made for the other: have it
    /// composed again. Nil removes the observer.
    public func setModeObserver(_ observer: (@Sendable () -> Void)?) {
        locked { onModeChange = observer }
    }

    // MARK: - Frames

    /// The compositor's: the lens frames of a request, for the surface to
    /// draw. False — nothing kept — when no surface draws: the compositor
    /// stitches the request itself. One call decides, so a request is never
    /// answered with a placeholder nobody draws.
    func put(_ frame: SphericalLensFrames) -> Bool {
        let cost = Self.cost(of: frame.lenses)
        let time = now()
        let (admitted, note) = admit(cost: cost, interval: frame.frameInterval, complete: !frame.lenses.contains { $0 == nil }, at: time)
        if let note { SphericalLog.write(.info, category: .media, note) }
        guard admitted else {
            locked { forgetDeferral(at: frame.seconds) }
            return false
        }
        // Copy on the compositor's queue, outside the frame queue's lock:
        // display-time lookups and gestures must not wait for an 8K copy.
        // A GPU copy is only committed here; `take` waits for it.
        // On failure the compositor stitches this request itself, never
        // handing out a placeholder without the pixels needed to draw it.
        guard let copy = bufferCopy.copy(frame.lenses) else {
            SphericalLog.write(.error, category: .media, "preview.copy.failed; composing frame directly")
            locked { forgetDeferral(at: frame.seconds) }
            return false
        }
        let owned = SphericalLensFrames(
            seconds: frame.seconds, lenses: copy.lenses, recipe: frame.recipe, frameInterval: frame.frameInterval
        )
        let (kept, notify): (Bool, (@Sendable () -> Void)?) = locked {
            guard defers else {
                forgetDeferral(at: owned.seconds)
                return (false, nil)
            }
            // Counted as the source's, the size the budget was decided on.
            queue.put(Held(frame: owned, copy: copy), at: owned.seconds, cost: cost)
            noteDeferral(at: owned.seconds)
            if unrefreshedSince == nil { unrefreshedSince = time }
            return (true, onActivity)
        }
        notify?()
        return kept
    }

    /// The surface's: the frame for composition time `seconds`, now on
    /// screen, with the player at `rate`. `sequence` changes when the time is
    /// composed again.
    /// Only the drawing surface takes, so a take is a refresh too.
    func take(at seconds: Double, rate: Double) -> (sequence: Int, frame: SphericalLensFrames)? {
        let (taken, resumed) = locked {
            let resumed = refreshed()
            let taken = queue.take(at: seconds, rate: rate).map { ($0.sequence, $0.payload) }
            if taken != nil { missingSince = nil }
            return (taken, resumed)
        }
        if resumed { SphericalLog.write(.info, category: .media, "preview.resumed; the surface takes frames again") }
        // Outside the lock: the compositor's next put must not wait for it.
        // Frames of look-ahead after the commit, the blit is long done.
        guard let (sequence, held) = taken, held.copy.waitUntilCopied() else { return nil }
        return (sequence, held.frame)
    }

    /// Tells the preview to draw the frame on screen again, after the view or the
    /// stabilization of its ``LiveSphericalView`` changed.
    public func noteViewChanged() {
        locked { defers ? onActivity : nil }?()
    }

    /// Drops every frame that is held, when the player goes away.
    public func removeAll() {
        locked { queue.removeAll() }
        bufferCopy.reset()
    }

    // MARK: - Frames nobody took

    /// Whether the composition stitches fisheye lens frames of 3840 × 3840 pixels and
    /// more from halves of them, while it draws the preview itself.
    ///
    /// For a device that cannot stitch such frames in time: halves take a quarter of the
    /// memory and of the reading, and the picture is softer. True on tvOS, where the
    /// composition always draws, and false elsewhere. It is read for every frame. What a
    /// ``SphericalPreviewPresenter`` draws is not changed, nor is anything that is exported.
    public var halvesLargeFisheyes: Bool {
        get { locked { halves } }
        set { locked { halves = newValue } }
    }

    static var largeFisheyesHalvedByDefault: Bool {
        #if os(tvOS)
        true
        #else
        false
        #endif
    }

    /// The compositor's: the viewport, as it draws it, or for an immersed viewer the
    /// whole sphere, larger than this item's window picture: at that size it would leave
    /// 5 pixels a degree all round. The player's own layer is not on screen meanwhile.
    /// The size is decided once and then kept, since the memory it is measured against
    /// moves; without a lens frame to measure there is none yet.
    func composedPicture(of frame: SphericalLensFrames, after size: RenderSize?) -> SphericalComposedPicture {
        let (surroundsViewer, halves) = locked { (wholeSphere, self.halves) }
        guard surroundsViewer else { return SphericalComposedPicture(halvesLargeFisheyes: halves) }
        var picture = SphericalComposedPicture(target: SphericalWholeSphereTarget(), size: size)
        if size == nil, let density = frame.sourcePixelsPerRadian {
            let decided = SphericalImmersiveCanvas.composed(
                sourcePixelsPerRadian: density, bytesPerPixel: frame.recipe.rendersDeep ? 8 : 4,
                frameInterval: frame.frameInterval, memoryCeiling: memoryCeiling
            )
            SphericalLog.write(.info, category: .media, "compositor.sphere \(decided.width)×\(decided.height)")
            picture.size = decided
        }
        return picture
    }

    /// The compositor's: a target of this box's own is the whole sphere.
    func noteComposed(_ buffer: CVPixelBuffer, as picture: SphericalComposedPicture, at seconds: Double) {
        let isWhole = picture.target != nil
        Self.markWholeSphere(isWhole, buffer)
        #if os(tvOS)
        if !isWhole { locked { lastStitch = seconds } }
        #endif
    }

    // MARK: - Premises (see the file header)

    /// The surface's: the output showed a placeholder at a time with no lens
    /// frames here, the player moving at `rate`. Kept up while playing for
    /// `missFallbackSeconds`, the preview is frozen: the compositor stitches
    /// until the next item (premise 5).
    func noteMissingLensFrames(rate: Double) {
        guard rate != 0 else { return }
        let time = now()
        let streak: Double? = locked {
            guard defers else { return nil }
            guard let since = missingSince else {
                missingSince = time
                return nil
            }
            return time - since > Self.missFallbackSeconds ? time - since : nil
        }
        guard let streak else { return }
        fallBack(.frozen, note: "preview.premise.frozen no lens frames for \(String(format: "%.2f", streak))s of playing placeholders; composing frames directly until the next item")
    }

    /// The surface's: the output showed, for composition time `seconds`, a
    /// frame that is not a placeholder. Fine when the compositor stitched that
    /// time; when it deferred it, the placeholder came back unrecognizable and
    /// the surface cannot tell what to draw: the compositor stitches from now
    /// on (premise 1).
    func noteComposedFrame(at seconds: Double) {
        let deferred = locked { wasDeferred(at: seconds) }
        guard deferred else { return }
        fallBack(.unrecognizedPlaceholder, note: "preview.premise.placeholder a deferred frame at \(String(format: "%.3f", seconds))s came back unmarked; composing frames directly for this player")
    }

    /// The drawing surface used up its retries. The mode observer refreshes
    /// a paused placeholder through the compositor, just as on a mode change.
    func noteRenderingFailed(by owner: AnyObject) {
        fallBack(.drawFailed, by: owner, note: "preview.draw.failed; composing frames directly until the next item")
    }

    /// The surface's: the player holds another item. A frozen preview gets
    /// another chance; an unrecognizable placeholder does not.
    func noteItemChanged() {
        update {
            lastStitch = nil
            missingSince = nil
            deferredTimes.removeAll()
            if brokenPremise?.lastsForThePlayer == false { brokenPremise = nil }
        }
    }

    /// The compositor's: `buffer` answers deferred requests from now on.
    func registerPlaceholder(_ buffer: CVPixelBuffer) {
        locked {
            guard !placeholders.contains(where: { $0 === buffer }) else { return }
            placeholders.append(buffer)
            // One per compositor; a few items' worth is plenty.
            if placeholders.count > 8 { placeholders.removeFirst() }
        }
    }

    /// Whether the output's `buffer` is a placeholder: its mark, or failing
    /// that, one the compositor registered.
    func isPlaceholder(_ buffer: CVPixelBuffer) -> Bool {
        Self.isPlaceholder(buffer) || locked { placeholders.contains { $0 === buffer } }
    }

    // MARK: - Placeholders

    private static let placeholderKey = "Trimly360Kit.previewPlaceholder"

    /// Marks `buffer` as the frame the compositor answers a deferred request
    /// with: nothing to look at, the surface draws that time.
    static func markPlaceholder(_ buffer: CVPixelBuffer) {
        CVBufferSetAttachment(buffer, placeholderKey as CFString, kCFBooleanTrue, .shouldNotPropagate)
    }

    static func isPlaceholder(_ buffer: CVPixelBuffer) -> Bool {
        CVBufferCopyAttachment(buffer, placeholderKey as CFString, nil) != nil
    }

    // MARK: - Whole-sphere frames

    private static let wholeSphereKey = "Trimly360Kit.wholeSphere"

    /// Says which of the two pictures the compositor drew into `buffer`,
    /// which comes from a pool and may carry an earlier frame's mark.
    static func markWholeSphere(_ isWhole: Bool, _ buffer: CVPixelBuffer) {
        if isWhole {
            CVBufferSetAttachment(buffer, wholeSphereKey as CFString, kCFBooleanTrue, .shouldNotPropagate)
        } else {
            CVBufferRemoveAttachment(buffer, wholeSphereKey as CFString)
        }
    }

    static func isWholeSphere(_ buffer: CVPixelBuffer) -> Bool {
        CVBufferCopyAttachment(buffer, wholeSphereKey as CFString, nil) != nil
    }

    // MARK: - Private

    private func fallBack(_ premise: BrokenPremise, by owner: AnyObject? = nil, note: String) {
        var changed = false
        update {
            if let owner, display !== owner { return }
            guard brokenPremise == nil || premise.lastsForThePlayer else { return }
            changed = brokenPremise != premise
            brokenPremise = premise
            missingSince = nil
        }
        if changed { SphericalLog.write(.error, category: .media, note) }
    }

    /// Under the lock.
    private func noteDeferral(at seconds: Double) {
        deferredTimes.removeAll { abs($0 - seconds) < SphericalFrameQueue<Held>.matchTolerance }
        deferredTimes.append(seconds)
        // The look-ahead and a little more, at any frame rate.
        if deferredTimes.count > 512 { deferredTimes.removeFirst(deferredTimes.count - 512) }
    }

    /// Under the lock: `seconds` was composed again and not deferred.
    private func forgetDeferral(at seconds: Double) {
        deferredTimes.removeAll { abs($0 - seconds) < SphericalFrameQueue<Held>.matchTolerance }
    }

    /// Under the lock.
    private func wasDeferred(at seconds: Double) -> Bool {
        deferredTimes.contains { abs($0 - seconds) < SphericalFrameQueue<Held>.matchTolerance }
    }

    /// Whether the compositor may leave a frame of `cost` bytes, every
    /// `interval` seconds, for the surface at `time` — and what to log about
    /// the decision, outside the lock. A frame missing a lens is cheaper but
    /// not another shape: it keeps the decision of the frames around it.
    private func admit(cost: Int, interval: Double?, complete: Bool, at time: Double) -> (Bool, String?) {
        locked {
            guard defers else { return (false, nil) }
            if let since = unrefreshedSince, time - since > Self.livenessTimeout {
                guard !lapsed else { return (false, nil) }
                lapsed = true
                return (false, "preview.lapsed no refresh for \(String(format: "%.2f", time - since))s; composing frames directly")
            }
            let interval = interval.flatMap { $0.isFinite && $0 > 0 ? $0 : nil }
            let candidate = Shape(cost: cost, interval: interval)
            var note: String?
            if shape == nil || (complete && candidate != shape) {
                shape = candidate
                let ceiling = memoryCeiling
                budget = SphericalPreviewBudget.make(frameCost: cost, frameInterval: interval, ceiling: ceiling)
                let fps = interval.map { String(format: "%.2f", 1 / $0) } ?? "?"
                if let budget {
                    queue.limit(count: budget.maximumCount, cost: budget.maximumCost)
                    note = "preview.budget frames=\(budget.maximumCount) bytes=\(budget.maximumCost) frameBytes=\(cost) fps=\(fps)"
                } else {
                    queue.removeAll()
                    note = "preview.budget none frameBytes=\(cost) fps=\(fps) ceiling=\(ceiling); the compositor stitches this source"
                }
            }
            return (budget != nil, note)
        }
    }

    /// Under the lock: the drawing surface refreshed. True when frames had
    /// been declined for want of one.
    private func refreshed() -> Bool {
        unrefreshedSince = nil
        defer { lapsed = false }
        return lapsed
    }

    /// The bytes `lenses` keep alive, a buffer passed twice counted once.
    private static func cost(of lenses: [CVPixelBuffer?]) -> Int {
        var seen: [CVPixelBuffer] = []
        var bytes = 0
        for case let lens? in lenses where !seen.contains(where: { $0 === lens }) {
            seen.append(lens)
            let planes = CVPixelBufferGetPlaneCount(lens)
            if planes == 0 {
                bytes += CVPixelBufferGetBytesPerRow(lens) * CVPixelBufferGetHeight(lens)
            } else {
                for plane in 0..<planes {
                    bytes += CVPixelBufferGetBytesPerRowOfPlane(lens, plane) * CVPixelBufferGetHeightOfPlane(lens, plane)
                }
            }
        }
        return bytes
    }

    /// Applies `change`, and when it flipped `defersToDisplay` — or handed the
    /// drawing to another surface — tells the observer: a paused frame was
    /// composed the other way, or handed to a surface that no longer draws, so
    /// it must be composed again. Leaving drops the frames kept for the surface.
    private func update(_ change: () -> Void) {
        let notify: (@Sendable () -> Void)? = locked {
            let before = defers
            let drewBefore = display.map(ObjectIdentifier.init)
            let wasWhole = wholeSphere
            change()
            let after = defers
            let handedOver = after && display.map(ObjectIdentifier.init) != drewBefore
            // The compositor's own frames are another picture from here on.
            guard before != after || handedOver || wasWhole != wholeSphere else { return nil }
            if !after {
                queue.removeAll()
                // From here the compositor stitches; nothing is deferred.
                deferredTimes.removeAll()
                missingSince = nil
            }
            // A surface newly drawing gets its own grace.
            _ = refreshed()
            presenting = false
            return onModeChange
        }
        if !defersToDisplay { bufferCopy.reset() }
        notify?()
    }

    /// Under the lock: the newest surface still attached.
    private var display: AnyObject? {
        surfaces.last { $0.owner != nil }?.owner
    }

    /// Under the lock: `showsWholeSphere`.
    private var wholeSphere: Bool {
        !suspended && surfaces.last { $0.owner != nil }?.drawsWholeSphere == true
    }

    /// Under the lock: what wakes the drawing surface.
    private var onActivity: (@Sendable () -> Void)? {
        surfaces.last { $0.owner != nil }?.onActivity
    }

    /// Under the lock.
    private var defers: Bool { display != nil && !suspended && brokenPremise == nil }

    private func locked<T>(_ body: () -> T) -> T {
        lock.lock()
        defer { lock.unlock() }
        return body()
    }
}
