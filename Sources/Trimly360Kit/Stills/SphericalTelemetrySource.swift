//
//  SphericalTelemetrySource.swift
//  Trimly360Kit
//
//  The way from a still to the telemetry of its file, kept apart from the
//  telemetry itself (`SphericalMotionData`): who reads it, and when, is the
//  renderer's and the caller's business.
//

import Foundation

/// How a still gets the telemetry of its file: a GoPro's gravity, which levels each
/// of its frames.
///
/// Nothing is read until a still needs it. The caller reads the file at most once
/// (``SphericalMotionReader/read(_:layout:)``) and lets every still wait for that
/// read.
//
// A closure has no equality, and this type does not pretend to: it is neither
// `Equatable` nor `Hashable` nor `Codable`, so it can only ride in a
// `SphericalStillContext`, never inside a key.
public nonisolated struct SphericalTelemetrySource: Sendable {
    private let reader: (@Sendable () async -> SphericalMotionData?)?

    /// - Parameter read: Gives the telemetry of the file, or nil when it has none or
    ///   could not be read. It may be called once for every still.
    public init(_ read: @escaping @Sendable () async -> SphericalMotionData?) {
        reader = read
    }

    private init() { reader = nil }

    /// No way to the telemetry: a still levels by the layout's start gravity.
    public static let none = SphericalTelemetrySource()

    /// Whether there is anything to read.
    var isAvailable: Bool { reader != nil }

    /// The telemetry, or nil when there is none to be had.
    func read() async -> SphericalMotionData? {
        await reader?()
    }
}
