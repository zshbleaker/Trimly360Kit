//
//  DJIRecordingEdges.swift
//  TrimlyMediaKit
//
//  Whether one DJI file goes on where another ended. DJI splits a long
//  recording into files; the counter each frame carries in its `djmd` record
//  tells a split from two recordings made one after the other.
//

import Foundation

/// The frame counter at the two ends of a DJI file, for telling whether two
/// files are parts of one recording.
///
/// The counter is in microseconds. Measured on an Osmo Action 5 Pro: it advances
/// by the duration of a frame, also across a split. Only differences are used;
/// what its zero means is not known.
public nonisolated struct DJIRecordingEdges: Equatable, Sendable {
    private static let sampleCount = 3
    private static let maximumSampleBytes = 16 * 1024
    private static let counterUnitsPerSecond = 1_000_000.0
    private static let roundingTolerance = 2.0

    let first: UInt64
    let last: UInt64
    let firstFrameSeconds: Double
    let lastFrameSeconds: Double

    package init(first: UInt64, last: UInt64, firstFrameSeconds: Double, lastFrameSeconds: Double) {
        self.first = first
        self.last = last
        self.firstFrameSeconds = firstFrameSeconds
        self.lastFrameSeconds = lastFrameSeconds
    }

    /// Whether `next` starts one frame after this file ends, to within two
    /// microseconds. Compare files of one camera only: two cameras count
    /// independently and can agree by chance.
    public func continues(with next: Self) -> Bool {
        Self.advances(from: last, to: next.first, by: lastFrameSeconds)
            && Self.advances(from: last, to: next.first, by: next.firstFrameSeconds)
    }

    /// The counter at the two ends of a file, from the first and the last three
    /// samples of its `djmd` track.
    ///
    /// Reads the track's sample tables and those samples synchronously on the
    /// calling thread: call it where blocking is allowed.
    ///
    /// - Returns: Nil for a file without such a track, or whose counter does not
    ///   advance frame by frame.
    /// - Throws: ``MP4ReadError`` when the tables cannot be read, and
    ///   the errors of `source` as they are.
    public static func read(_ source: any MediaByteSource) throws -> Self? {
        let samples = try MP4SampleTable.edgeSamples(source, entry: "djmd", count: sampleCount)
        guard samples.count == sampleCount * 2,
              samples.allSatisfy({ MP4SampleTable.fits($0, length: source.length, maximumSize: maximumSampleBytes) })
        else { return nil }
        let payloads = try source.read(samples.map { Int64($0.offset)..<(Int64($0.offset) + Int64($0.size)) })
        let ticks = payloads.compactMap(counter)
        guard ticks.count == samples.count else { return nil }
        let tail = samples.count - sampleCount
        for i in [0, 1, tail, tail + 1] {
            guard advances(from: ticks[i], to: ticks[i + 1], by: samples[i + 1].time - samples[i].time) else { return nil }
        }
        return Self(first: ticks[0], last: ticks[tail + 2],
                    firstFrameSeconds: samples[0].duration, lastFrameSeconds: samples[tail + 2].duration)
    }

    package static func counter(_ data: Data) -> UInt64? {
        guard let frame = ProtobufWireReader.path(data, [3, 1]),
              let fields = try? ProtobufWireReader.fields(frame) else { return nil }
        return fields.first { $0.number == 2 && $0.wireType == ProtoField.varint }?.integer
    }

    private static func advances(from start: UInt64, to end: UInt64, by seconds: Double) -> Bool {
        end > start && seconds > 0
            && abs(Double(end - start) - seconds * counterUnitsPerSecond) <= roundingTolerance
    }
}
