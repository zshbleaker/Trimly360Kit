//
//  SphericalPreviewBudget.swift
//  Trimly360Kit
//
//  How many lens frames the display-time preview may keep waiting for the
//  display (`SphericalPreviewFrames`) — the pure decision.
//
//  The queue must hold AVPlayer's look-ahead: frames are asked for a median
//  0.23 s, p95 0.32 s before they are shown (measured on a Mac). A queue too
//  small for it evicts frames the display has yet to reach, and every such frame
//  is a miss: 1 GiB holds 12 frames of an 8K50 recording (two 3840² 10-bit
//  lenses, about 88 MB a frame) — 0.24 s, so about 10% of the frames would be
//  missed all the time. And a fixed limit is the same on a 48 GB Mac and an
//  8 GB iPhone.
//
//  So the budget is the look-ahead at the source's frame rate, with headroom
//  when it is cheap, inside a share of this device's memory. When that share
//  cannot hold even the p95 look-ahead of this source, there is no budget:
//  the compositor stitches the item itself (the path it takes with no surface
//  attached), and a drag trails by the look-ahead — worse to follow, never a
//  stream of missed frames.
//
//  Pure logic: Foundation only; `Memory.device` reads this process's limits.
//

import Foundation
#if os(iOS) || os(tvOS) || os(visionOS)
import os
#endif

nonisolated struct SphericalPreviewBudget: Equatable, Sendable {
    /// What the preview's lens frames may take of this device's memory.
    nonisolated struct Memory: Equatable, Sendable {
        var physical: UInt64
        /// What this process may still allocate before the system ends it;
        /// nil where there is no such limit (macOS, a simulator).
        var available: UInt64?
        /// The share of `physical` the queue may hold.
        var share: Double

        /// This device: a quarter of a Mac's memory; an eighth of an iPhone's
        /// or iPad's (whose foreground limit is a fraction of it, shared with
        /// the decoders and the rest of the app), and never more than half of
        /// what the process may still allocate.
        static var device: Memory {
            #if os(macOS)
            Memory(physical: ProcessInfo.processInfo.physicalMemory, available: nil, share: 0.25)
            #else
            #if targetEnvironment(simulator)
            let isSimulator = true
            #else
            let isSimulator = false
            #endif
            return Memory(
                physical: ProcessInfo.processInfo.physicalMemory,
                available: available(reported: UInt64(os_proc_available_memory()), isSimulator: isSimulator),
                share: 0.125
            )
            #endif
        }

        /// What `os_proc_available_memory` says, as `available`. A simulator's
        /// process has no limit and is told 0 (measured on visionOS 27.3). On a
        /// device 0 is a process already over its limit.
        static func available(reported: UInt64, isSimulator: Bool) -> UInt64? {
            isSimulator && reported == 0 ? nil : reported
        }
    }

    let maximumCount: Int
    let maximumCost: Int

    /// AVPlayer's p95 look-ahead (see above): what the queue must cover.
    static var lookAheadSeconds: Double { 0.32 }
    /// What it covers when memory allows: half as much again, for bursts.
    static var headroom: Double { 1.5 }
    /// Beyond the look-ahead: the frame on screen and the one arriving.
    static var spareFrames: Int { 2 }
    /// The headroom stops here for small frames; the look-ahead itself never does.
    static var comfortableFrames: Int { 64 }
    /// Whatever the device: 2 GiB.
    static var absoluteCeiling: Int { 1 << 31 }
    /// A frame rate that is not known is taken as 60 fps — more frames, not fewer.
    static var unknownFrameInterval: Double { 1.0 / 60 }

    /// The bytes the queue may hold on a device with `memory`.
    static func ceiling(_ memory: Memory) -> Int {
        let share = memory.share.isFinite ? min(max(memory.share, 0), 1) : 0
        var bytes = Double(memory.physical) * share
        if let available = memory.available { bytes = min(bytes, Double(available) / 2) }
        return Int(min(bytes, Double(absoluteCeiling)))
    }

    /// The budget for frames of `frameCost` bytes every `frameInterval`
    /// seconds within `ceiling` bytes; nil when the ceiling cannot hold the
    /// look-ahead (the compositor stitches instead).
    static func make(frameCost: Int, frameInterval: Double?, ceiling: Int) -> SphericalPreviewBudget? {
        let interval = frameInterval.flatMap { $0.isFinite && $0 > 0 ? max($0, 1.0 / 1000) : nil } ?? unknownFrameInterval
        // A hair under, so 0.32 s at 50 fps is 16 frames, not 17 by rounding.
        func frames(covering seconds: Double) -> Int { Int((seconds / interval - 1e-9).rounded(.up)) + spareFrames }
        let needed = frames(covering: lookAheadSeconds)
        let wanted = max(needed, min(comfortableFrames, frames(covering: lookAheadSeconds * headroom)))
        guard ceiling > 0 else { return nil }
        guard frameCost > 0 else { return SphericalPreviewBudget(maximumCount: wanted, maximumCost: ceiling) }
        let fitting = ceiling / frameCost
        guard fitting >= needed else { return nil }
        let count = min(wanted, fitting)
        return SphericalPreviewBudget(maximumCount: count, maximumCost: count * frameCost)
    }
}
