//
//  SphericalLog.swift
//  Trimly360Kit
//
//  The library writes no log of its own. A caller that wants to know what the
//  compositor and the preview do sets a sink and writes the messages where its
//  own go.
//

import Foundation
import Synchronization

/// Diagnostics for a caller that wants them. The library is silent, and no
/// message is even put together, until a sink is set.
///
/// ```swift
/// SphericalLog.setSink { level, category, message in
///     logger.log(level: level == .error ? .error : .debug, "\(message, privacy: .public)")
/// }
/// ```
///
/// Messages are English and for developers: times, sizes, counts and the
/// descriptions of errors. They carry no file name, path or serial number. Their
/// wording is not part of the library's interface.
public nonisolated enum SphericalLog {
    /// How much a message matters.
    public enum Level: Sendable {
        /// A regular report, such as one every two seconds of playback.
        case debug
        /// Something changed that explains what follows.
        case info
        /// A frame could not be drawn, or a preview fell back.
        case error
    }

    /// What was being rendered.
    public enum Category: String, Sendable {
        /// Playback, previews and stills.
        case media
        /// A video that is written.
        case export
    }

    private static let sink = Mutex<(@Sendable (Level, Category, String) -> Void)?>(nil)

    /// Sends every message of the process to `handler`, in place of an earlier
    /// one. Nil stops them.
    ///
    /// `handler` is called synchronously on whatever thread the message comes
    /// from, render queues included, so it has to return quickly.
    public static func setSink(_ handler: (@Sendable (Level, Category, String) -> Void)?) {
        sink.withLock { $0 = handler }
    }

    static func write(_ level: Level, category: Category, _ message: @autoclosure () -> String) {
        guard let handler = sink.withLock({ $0 }) else { return }
        handler(level, category, message())
    }
}
