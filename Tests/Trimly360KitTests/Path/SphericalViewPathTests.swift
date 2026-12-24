//
//  SphericalViewPathTests.swift
//  Trimly360KitTests
//
//  The view as a function of source time: keys, interpolation (shortest yaw arc,
//  linear pitch / FOV), the pause-time point edit, the playback recording,
//  slicing a clip's range, angular simplification and the codec (a constant path
//  is a `SphericalView` record).
//

import Foundation
import Testing
@testable import Trimly360Kit

@Suite("Spherical view path")
struct SphericalViewPathTests {
    // MARK: - Helpers

    private typealias Path = SphericalViewPath

    private func view(_ yaw: Double, _ pitch: Double = 0, _ fov: Double = 90) -> SphericalView {
        SphericalView(yawDegrees: yaw, pitchDegrees: pitch, fovDegrees: fov)
    }

    private func key(_ time: Double, _ yaw: Double, pitch: Double = 0, fov: Double = 90, hold: Bool = false) -> Path.Key {
        Path.Key(time: time, view: view(yaw, pitch, fov), easesToNext: !hold)
    }

    private func path(_ keys: Path.Key...) -> Path {
        Path(keys: keys)!
    }

    private func sample(_ time: Double, _ yaw: Double, pitch: Double = 0, fov: Double = 90) -> Path.Sample {
        Path.Sample(time: time, view: view(yaw, pitch, fov))
    }

    private func same(_ a: SphericalView, _ b: SphericalView, tolerance: Double = 1e-9) -> Bool {
        var yaw = (a.yawDegrees - b.yawDegrees).truncatingRemainder(dividingBy: 360)
        if yaw > 180 { yaw -= 360 } else if yaw < -180 { yaw += 360 }
        return abs(yaw) <= tolerance
            && abs(a.pitchDegrees - b.pitchDegrees) <= tolerance
            && abs(a.fovDegrees - b.fovDegrees) <= tolerance
    }

    private func encoded<T: Encodable>(_ value: T) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        return try encoder.encode(value)
    }

    /// A deterministic hand-drag-like walk: the yaw speed and the pitch
    /// wander, the FOV breathes, at 30 samples a second.
    private func walk(seconds: Double, rate: Double = 30, seed: UInt64 = 0x5EED) -> [Path.Sample] {
        var state = seed
        func random() -> Double {
            state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            return Double(state >> 11) / Double(1 << 53) - 0.5
        }
        var yaw = 0.0, pitch = 0.0, yawSpeed = 0.0
        var samples: [Path.Sample] = []
        for index in 0...Int(seconds * rate) {
            let time = Double(index) / rate
            yawSpeed = min(max(yawSpeed + random() * 40, -120), 120)
            yaw += yawSpeed / rate
            pitch = min(max(pitch + random() * 2, -60), 60)
            let fov = 90 + 30 * sin(time / 3)
            samples.append(Path.Sample(time: time, view: SphericalView(yawDegrees: yaw, pitchDegrees: pitch, fovDegrees: fov).normalized))
        }
        return samples
    }

    private func maximumError(of simplified: Path, against original: Path, at times: [Double]) -> Double {
        times.map { Path.distanceDegrees(simplified.view(at: $0), original.view(at: $0)) }.max() ?? 0
    }

    // MARK: - Constant paths

    @Test("a constant path returns its view at every time, normalised, without the render-only scale")
    func constant() {
        let pathOfView = Path(view(30, 10, 70))
        #expect(pathOfView.isConstant)
        #expect(pathOfView.keys.count == 1)
        for time in [-100, 0, 5.5, 1e6, .nan, .infinity, -.infinity] {
            #expect(pathOfView.view(at: time) == view(30, 10, 70))
        }
        #expect(Path(view(190)).view(at: 0).yawDegrees == -170)
    }

    @Test("a single key is a constant path wherever it sits, and its key never eases")
    func singleKey() {
        let single = path(key(5, 40))
        #expect(single.isConstant)
        #expect(single == Path(view(40)))
        #expect(single.keys.last?.easesToNext == false)
        #expect(single.view(at: 0) == view(40) && single.view(at: 100) == view(40))
    }

    @Test("keys that all show the same view collapse to the constant path")
    func equalKeysCollapse() {
        let collapsed = path(key(0, 15, pitch: 5), key(3, 15, pitch: 5, hold: true), key(7, 15, pitch: 5))
        #expect(collapsed.isConstant)
        #expect(collapsed == Path(view(15, 5)))
    }

    @Test("keys are sorted, a repeated time keeps the last key, non-finite times are dropped, the last key holds")
    func keyCleanup() {
        let messy = Path(keys: [key(4, 40), key(.nan, 99), key(0, 0), key(2, 10), key(2, 20), key(.infinity, 77)])!
        #expect(messy.keys.map(\.time) == [0, 2, 4])
        #expect(messy.view(at: 2).yawDegrees == 20)
        #expect(messy.keys.last?.easesToNext == false)
        #expect(!messy.isConstant)
        #expect(Path(keys: []) == nil)
        #expect(Path(keys: [key(.nan, 10), key(-.infinity, 20)]) == nil)
        let nonFiniteView = Path(keys: [Path.Key(time: 0, view: SphericalView(yawDegrees: .nan, pitchDegrees: 200, fovDegrees: .infinity), easesToNext: true), key(1, 10)])!
        #expect(nonFiniteView.view(at: 0) == view(0, 90, 90))
    }

    // MARK: - Interpolation

    @Test("between two easing keys pitch and FOV are linear, before the first and after the last the end keys hold")
    func interpolation() {
        let moving = path(key(0, 0, fov: 60), key(2, 40, pitch: 20, fov: 100))
        #expect(!moving.isConstant)
        #expect(same(moving.view(at: 1), view(20, 10, 80)))
        #expect(same(moving.view(at: 0.5), view(10, 5, 70)))
        #expect(moving.view(at: 0) == view(0, 0, 60))
        #expect(moving.view(at: -3) == view(0, 0, 60))
        #expect(moving.view(at: 2) == view(40, 20, 100))
        #expect(moving.view(at: 9) == view(40, 20, 100))
        #expect(moving.view(at: -.infinity) == view(0, 0, 60))
        #expect(moving.view(at: .infinity) == view(40, 20, 100))
        #expect(moving.view(at: .nan) == view(0, 0, 60))
    }

    @Test("the yaw takes the short way across ±180 in both directions")
    func shortestArc() {
        let east = path(key(0, 170), key(1, -170))
        #expect(same(east.view(at: 0.25), view(175)))
        #expect(same(east.view(at: 0.5), view(180)))
        #expect(same(east.view(at: 0.75), view(-175)))
        let west = path(key(0, -170), key(1, 170))
        #expect(same(west.view(at: 0.25), view(-175)))
        #expect(same(west.view(at: 0.75), view(175)))
        let small = path(key(0, 10), key(1, -10))
        #expect(same(small.view(at: 0.5), view(0)), "a small turn through zero does not go round the back")
    }

    @Test("a holding key keeps its view up to the next key")
    func holding() {
        let held = path(key(0, 0, hold: true), key(2, 40))
        #expect(held.view(at: 1.9) == view(0))
        #expect(held.view(at: 2) == view(40))
    }

    // MARK: - Point edit

    @Test("a point edit on a constant path turns the whole path")
    func pointEditConstant() {
        #expect(Path(view(10)).setting(view(80, 5), at: 5) == Path(view(80, 5)))
    }

    @Test("a point edit inside a holding segment turns that segment from its starting key")
    func pointEditHolding() {
        let held = path(key(0, 0, hold: true), key(4, 40, hold: true), key(8, 80))
        let edited = held.setting(view(-30), at: 5)
        #expect(edited.keys.map(\.time) == [0, 4, 8])
        #expect(edited.view(at: 4) == view(-30) && edited.view(at: 5) == view(-30) && edited.view(at: 7.9) == view(-30))
        #expect(edited.view(at: 3.9) == view(0))
        #expect(edited.view(at: 8) == view(80))
    }

    @Test("a point edit inside an easing segment adds a key the motion passes through")
    func pointEditEasing() {
        let moving = path(key(0, 0), key(4, 40))
        let edited = moving.setting(view(90), at: 1)
        #expect(edited.keys.map(\.time) == [0, 1, 4])
        #expect(edited.keys[1].easesToNext)
        #expect(edited.view(at: 1) == view(90))
        #expect(edited.view(at: 0) == view(0) && edited.view(at: 4) == view(40))
        #expect(same(edited.view(at: 2.5), view(65)))
        let onKey = moving.setting(view(-20), at: 0)
        #expect(onKey.keys.map(\.time) == [0, 4])
        #expect(onKey.view(at: 0) == view(-20) && same(onKey.view(at: 2), view(10)))
    }

    @Test("a point edit before the first key turns the first key, after the last key the last")
    func pointEditOutside() {
        let moving = path(key(2, 0), key(4, 40))
        let before = moving.setting(view(-50), at: 1)
        #expect(before.keys.map(\.time) == [2, 4])
        #expect(before.view(at: 1) == view(-50) && before.view(at: 2) == view(-50))
        let after = moving.setting(view(120), at: 10)
        #expect(after.keys.map(\.time) == [2, 4])
        #expect(after.view(at: 4) == view(120) && after.view(at: 10) == view(120))
        #expect(moving.setting(view(70), at: .nan) == moving, "a time that is not a number edits nothing")
    }

    // MARK: - Recording

    @Test("a recording over a constant path keeps the view before it and holds its last sample after it")
    func recordingOverConstant() {
        let recorded = Path(view(0)).recording([sample(2, 20), sample(3, 40), sample(4, 30)])
        #expect(recorded.keys.map(\.time) == [0, 2, 3, 4])
        #expect(recorded.keys.map(\.easesToNext) == [false, true, true, false])
        #expect(recorded.view(at: 1.99) == view(0))
        #expect(same(recorded.view(at: 2.5), view(30)))
        #expect(recorded.view(at: 10) == view(30))
    }

    @Test("a recording replaces the keys inside its span and keeps the keys outside it")
    func recordingReplacesSpan() {
        let original = path(key(0, 0, hold: true), key(5, 10, hold: true), key(10, 20, hold: true), key(20, 30))
        let recorded = original.recording([sample(4, 40), sample(6, 50), sample(8, 60), sample(12, 70)])
        #expect(recorded.keys.map(\.time) == [0, 4, 6, 8, 12, 20])
        #expect(recorded.keys.first == original.keys.first)
        #expect(recorded.keys.last == original.keys.last)
        #expect(recorded.keys[4].easesToNext == false)
        #expect(recorded.view(at: 3.9) == view(0))
        #expect(same(recorded.view(at: 5), view(45)))
        #expect(recorded.view(at: 15) == view(70))
        #expect(recorded.view(at: 20) == view(30))
    }

    @Test("a recording that starts on the picture leaves the easing motion before it unchanged and rejoins at the next key")
    func recordingContinuity() {
        let moving = path(key(0, 0), key(10, 100))
        let recorded = moving.recording([sample(4, 40), sample(5, 50), sample(6, 70)])
        for time in [0, 1, 2, 3, 3.9] {
            #expect(same(recorded.view(at: time), moving.view(at: time)))
        }
        #expect(same(recorded.view(at: 5.5), view(60)))
        #expect(recorded.view(at: 8) == view(70))
        #expect(recorded.view(at: 10) == view(100))
    }

    @Test("punching out: the released view holds, then eases into the old path's value at the rejoin time; old keys after it stay")
    func recordingRejoinsOldPath() {
        let old = path(key(0, 0), key(10, 100), key(20, 0, hold: true), key(30, 50))
        let recorded = old.recording([sample(4, 40), sample(5, 60), sample(6, 80)], rejoiningOldPath: true)
        // Before the recording nothing moved.
        for time in [0, 2, 3.9] { #expect(same(recorded.view(at: time), old.view(at: time), tolerance: 0.011)) }
        // The released view holds for `rejoinHoldSeconds` (gap 4 s: 0.5 s) ...
        #expect(same(recorded.view(at: 6.4), view(80)))
        // ... then eases over `rejoinSeconds` into the old path's own value there.
        let rejoin = 6 + Path.rejoinHoldSeconds + Path.rejoinSeconds
        #expect(same(recorded.view(at: rejoin), old.view(at: rejoin), tolerance: 0.011))
        #expect(abs(recorded.view(at: rejoin - 0.001).yawDegrees - recorded.view(at: rejoin + 0.001).yawDegrees) < 1.5, "no snap")
        // From there on it is the old path, keys after the recording included.
        for time in [8, 9.9, 10, 15, 20, 25, 30, 40] {
            #expect(same(recorded.view(at: Double(time)), old.view(at: Double(time)), tolerance: 0.011), "t=\(time)")
        }
        #expect(recorded.keys.contains { $0.time == 10 } && recorded.keys.contains { $0.time == 30 })
    }

    @Test("punching out with no later key is just the recording: the last view holds")
    func recordingRejoinWithoutLaterKeys() {
        let old = path(key(0, 0), key(10, 100))
        let samples = [sample(11, 40), sample(12, 60)]
        #expect(old.recording(samples, rejoiningOldPath: true) == old.recording(samples))
        let constant = Path(view(0))
        #expect(constant.recording(samples, rejoiningOldPath: true) == constant.recording(samples))
    }

    @Test("a recording directly before a cut keeps both times without duplicate keys")
    func recordingRejoinAtAdjacentCut() {
        let cut = 2.0
        let release = cut.nextDown
        let old = path(key(0, 0, hold: true), key(cut, 90))
        let recorded = old.recording([sample(release, -30)], rejoiningOldPath: true)
        #expect(recorded.keys.map(\.time) == [0, release, cut])
        #expect(recorded.view(at: release) == view(-30))
        #expect(recorded.view(at: cut) == view(90))
    }

    @Test("punching out right before the next key: the transition is clamped to the gap and adds no extra key")
    func recordingRejoinClampedToGap() {
        let old = path(key(0, 0, hold: true), key(5, 50))
        let recorded = old.recording([sample(4, 20), sample(4.6, 30)], rejoiningOldPath: true)
        #expect(recorded.view(at: 5) == view(50))
        #expect(recorded.keys.last == old.keys.last)
        #expect(recorded.keys.filter { $0.time > 4.6 }.count == 2, "the hold's end and the old key; the transition ends on the old key")
        #expect(abs(recorded.view(at: 5 - 0.001).yawDegrees - 50) < 1, "eased in, not snapped")
    }

    @Test("punching out of a holding old stretch rejoins on the old key's view and keeps holding")
    func recordingRejoinHoldingStretch() {
        let old = path(key(0, 0, hold: true), key(10, 90, hold: true), key(20, 10))
        let recorded = old.recording([sample(2, 30), sample(3, 40)], rejoiningOldPath: true)
        #expect(recorded.view(at: 8) == view(0), "the old path held 0 there; the rejoin lands on it")
        #expect(recorded.view(at: 9.99) == view(0))
        #expect(recorded.view(at: 10) == view(90))
    }

    @Test("laterKeysLost counts old keys after the new path's last new key that the new path no longer has")
    func laterKeysLost() {
        let old = path(key(0, 0), key(10, 100), key(20, 0, hold: true), key(30, 50))
        let samples = [sample(4, 40), sample(6, 80)]
        #expect(old.recording(samples, rejoiningOldPath: true).laterKeysLost(from: old) == 0)
        #expect(old.holding(after: 4).laterKeysLost(from: old) == 3)
        #expect(old.laterKeysLost(from: old) == 0)
        #expect(Path(view(0)).laterKeysLost(from: old) == 3)
        #expect(old.laterKeysLost(from: Path(view(0))) == 0)
    }

    @Test("a single sample turns to its view at its time and holds; no samples change nothing")
    func recordingEdges() {
        let constant = Path(view(0))
        let turned = constant.recording([sample(5, 45)])
        #expect(turned.keys.map(\.time) == [0, 5])
        #expect(turned.view(at: 4.9) == view(0) && turned.view(at: 6) == view(45))
        #expect(constant.recording([]) == constant)
        #expect(constant.recording([sample(.nan, 10), sample(.infinity, 20)]) == constant)
        #expect(constant.recording([sample(.nan, 10), sample(2, 20)]) == constant.recording([sample(2, 20)]))
    }

    @Test("samples out of order are sorted, and of two at one time the later one wins")
    func recordingOrder() {
        let recorded = Path(view(0)).recording([sample(3, 30), sample(1, 10), sample(2, 20), sample(2, 25)])
        #expect(recorded.keys.map(\.time) == [0, 1, 2, 3])
        #expect(recorded.view(at: 2) == view(25))
    }

    // MARK: - Slice

    @Test("a slice shows the same views over its range and starts and ends on keys at the bounds")
    func slice() {
        let original = path(key(0, 0), key(10, 100, hold: true), key(20, 50))
        let sliced = original.slice(5...15)
        #expect(sliced.keys.first?.time == 5 && sliced.keys.last?.time == 15)
        #expect(sliced.keys.first?.easesToNext == true)
        for time in [5, 7.5, 10, 12, 15] {
            #expect(same(sliced.view(at: time), original.view(at: time)))
        }
        #expect(same(sliced.view(at: 0), view(50)))
        #expect(sliced.view(at: 20) == view(100))
    }

    @Test("a slice of a constant path, an instant, or a holding stretch is constant")
    func constantSlices() {
        let original = path(key(0, 0), key(10, 100, hold: true), key(20, 50))
        #expect(Path(view(30)).slice(2...8) == Path(view(30)))
        #expect(original.slice(2.5...2.5) == Path(view(25)))
        #expect(original.slice(11...19) == Path(view(100)))
    }

    @Test("a slice before the first key starts on the first key's view")
    func sliceBeforeFirstKey() {
        let original = path(key(2, 0), key(4, 40))
        let sliced = original.slice(0...3)
        #expect(sliced.view(at: 1) == view(0))
        #expect(same(sliced.view(at: 3), view(20)))
        #expect(sliced.keys.last?.time == 3)
    }

    @Test("two paths that agree over a range have equal slices of it")
    func equalSlices() {
        let one = path(key(0, 0, hold: true), key(10, 50))
        let other = path(key(-5, 0, hold: true), key(20, -90))
        #expect(one.slice(1...9) == other.slice(1...9))
        #expect(one.slice(1...11) != other.slice(1...11))
    }

    // MARK: - Distance and simplification

    @Test("the distance between views is the relative rotation angle or their FOV difference, whichever is larger")
    func distance() {
        #expect(abs(Path.distanceDegrees(.front, .right) - 90) < 1e-9)
        #expect(abs(Path.distanceDegrees(view(179), view(-179)) - 2) < 1e-9)
        #expect(abs(Path.distanceDegrees(view(0, 0, 60), view(0, 0, 90)) - 30) < 1e-9)
        #expect(abs(Path.distanceDegrees(view(0, 90), view(120, 90)) - 120) < 1e-9)
        #expect(abs(Path.distanceDegrees(view(0), view(90, 90)) - 120) < 1e-9)
        #expect(Path.distanceDegrees(view(33, 12, 70), view(33, 12, 70)) == 0)
    }

    @Test("simplification drops keys on a straight line and keeps corners")
    func simplifyLine() {
        let line = Path(view(0)).recording((0...10).map { sample(Double($0), Double($0) * 10) })
        let simple = line.simplified(toleranceDegrees: 0.2)
        #expect(simple.keys.map(\.time) == [0, 10])
        #expect(same(simple.view(at: 3.5), view(35), tolerance: 1e-6))
        let corner = Path(view(0)).recording([sample(0, 0), sample(5, 50), sample(10, 0)])
        #expect(corner.simplified(toleranceDegrees: 0.2).keys.map(\.time) == [0, 5, 10])
        let pitchAndZoom = Path(view(0)).recording([sample(0, 0, fov: 60), sample(5, 0, fov: 100), sample(10, 0, fov: 60)])
        #expect(pitchAndZoom.simplified(toleranceDegrees: 0.2).keys.count == 3, "the FOV counts")
    }

    @Test("simplification keeps every original sample within the tolerance")
    func simplifyNoise() {
        let samples = (0...300).map { index -> Path.Sample in
            let time = Double(index) / 30
            return sample(time, 10 * time + 0.05 * sin(37 * time))
        }
        let original = Path(view(0)).recording(samples)
        let simple = original.simplified(toleranceDegrees: 0.2)
        #expect(simple.keys.count < 10)
        #expect(maximumError(of: simple, against: original, at: samples.map(\.time)) <= 0.2)
    }

    @Test("simplification does not cut across a spin longer than half a turn")
    func simplifySpin() {
        let spin = Path(view(0)).recording((0...6).map { sample(Double($0), Double($0) * 60) })
        let simple = spin.simplified(toleranceDegrees: 0.2)
        #expect(simple.keys.count > 2)
        #expect(maximumError(of: simple, against: spin, at: stride(from: 0, through: 6, by: 0.25).map { $0 }) <= 0.2)
    }

    @Test("simplification keeps holding keys and drops a hold that repeats the one before it")
    func simplifyHolds() {
        let held = path(key(0, 0, hold: true), key(5, 0, hold: true), key(10, 40))
        #expect(held.simplified(toleranceDegrees: 0.2).keys.map(\.time) == [0, 10])
        let steps = path(key(0, 0, hold: true), key(5, 20, hold: true), key(10, 40))
        #expect(steps.simplified(toleranceDegrees: 30).keys.map(\.time) == [0, 5, 10], "a hold is a jump, not a sample")
    }

    @Test("a tolerance that is negative or not a number is zero")
    func simplifyBadTolerance() {
        let corner = Path(view(0)).recording([sample(0, 0), sample(5, 50), sample(10, 0)])
        #expect(corner.simplified(toleranceDegrees: -1) == corner.simplified(toleranceDegrees: 0))
        #expect(corner.simplified(toleranceDegrees: .nan) == corner.simplified(toleranceDegrees: 0))
        #expect(corner.simplified(toleranceDegrees: -1).keys.count == 3)
    }

    @Test("a key budget widens the tolerance until the path fits instead of truncating it")
    func simplifyBudget() {
        let samples = walk(seconds: 20)
        let original = Path(view(0)).recording(samples)
        let fitted = original.simplified(toleranceDegrees: 0.2, maximumKeys: 20)
        #expect(fitted.keys.count <= 20)
        #expect(fitted.keys.first?.time == samples.first?.time && fitted.keys.last?.time == samples.last?.time)
        let unbounded = original.simplified(toleranceDegrees: 0.2)
        #expect(unbounded.keys.count > 20)
        #expect(original.simplified(toleranceDegrees: 0.2, maximumKeys: 100_000) == unbounded)
    }

    @Test("a minute of hand drag stays within tolerance through the codec and far below a record's budget")
    func minuteOfDrag() throws {
        let samples = walk(seconds: 60)
        let original = Path(view(0)).recording(samples)
        let simple = original.simplified(toleranceDegrees: 0.2)
        let data = try encoded(simple)
        let decoded = try JSONDecoder().decode(Path.self, from: data)
        #expect(simple.keys.count < samples.count)
        #expect(maximumError(of: decoded, against: original, at: samples.map(\.time)) <= 0.2)
        #expect(data.count < 256 * 1024)
    }

    // MARK: - Codec

    @Test("a constant path encodes as a view record, and a view record decodes as a constant path")
    func constantCodec() throws {
        let finely = view(12.3456, -7.891, 63.21)
        #expect(Path(finely).view(at: 0) == finely, "a constant path is not quantised")
        #expect(try encoded(Path(finely)) == encoded(finely))
        #expect(try JSONDecoder().decode(Path.self, from: encoded(finely)) == Path(finely))
        #expect(try JSONDecoder().decode(Path.self, from: Data("{}".utf8)) == Path(.front))
        #expect(try JSONDecoder().decode(Path.self, from: Data(#"{"yawDegrees":30}"#.utf8)) == Path(view(30)))
    }

    @Test("a moving path is quantised to 0.01° and round-trips to an equal value")
    func movingCodec() throws {
        let moving = path(key(0, 12.3456, pitch: -7.891, fov: 63.214), key(1.5, 20, hold: true), key(4.25, -179.999))
        #expect(moving.keys[0].view == view(12.35, -7.89, 63.21))
        #expect(moving.keys[2].view.yawDegrees == 180)
        let data = try encoded(moving)
        #expect(String(decoding: data, as: UTF8.self).contains("\"keys\""))
        let decoded = try JSONDecoder().decode(Path.self, from: data)
        #expect(decoded == moving)
        #expect(try encoded(decoded) == data)
        #expect(decoded.keys.map(\.easesToNext) == [true, false, false])
    }

    @Test("a record with an empty key list does not decode")
    func emptyKeysCodec() {
        #expect(throws: DecodingError.self) {
            try JSONDecoder().decode(Path.self, from: Data(#"{"keys":[]}"#.utf8))
        }
    }
}
