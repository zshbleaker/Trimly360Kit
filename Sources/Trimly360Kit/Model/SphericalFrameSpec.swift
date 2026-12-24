//
//  SphericalFrameSpec.swift
//  Trimly360Kit
//
//  What a still of a 360° file is, for a cache: the key a caller finds a stored
//  picture by. It leaves out everything that only says how the picture was
//  rendered.
//

import CryptoKit
import Foundation
import Synchronization

/// The identity of a still of a 360° file: its layout and nothing else. A still
/// shows the level front view, whatever the user looks at or exports, so posters
/// and filmstrips stay valid when that changes.
///
/// Use ``cacheKey`` to find a stored still, together with what identifies the
/// file, the time and the size.
public nonisolated struct SphericalFrameSpec: Codable, Hashable, Sendable {
    /// The layout of the file.
    public let layout: SphericalLayout

    init(layout: SphericalLayout) {
        self.layout = layout
    }

    private enum CodingKeys: String, CodingKey { case layout, legacyView = "defaultView" }

    /// Refuses an older encoding that depended on the view.
    public init(from decoder: any Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        // A still stored with a view may show any direction: render it again
        // rather than taking those pixels as the front view.
        guard !values.contains(.legacyView) else {
            throw DecodingError.dataCorruptedError(forKey: .legacyView, in: values, debugDescription: "view-dependent still cache")
        }
        layout = try values.decode(SphericalLayout.self, forKey: .layout)
    }

    public func encode(to encoder: any Encoder) throws {
        var values = encoder.container(keyedBy: CodingKeys.self)
        try values.encode(layout, forKey: .layout)
    }

    /// A key for stored stills: a version, and a digest of the layout. Equal
    /// layouts have equal keys, also across launches and versions of the library,
    /// unless a release changes how a still looks. Cheap to ask for repeatedly.
    public var cacheKey: String { SphericalStillKeyMemo.shared.key(for: layout) }

    /// The version part of the key. Callers find stored stills by the key's
    /// spelling, so changing it renders every 360° still again, once. `v2`: a
    /// `v1` still may be the black frame a too-small Core Image memory limit
    /// leaves.
    static let stillKeyVersion = "still-front-v2"

    /// The key itself: the layout's sorted-keys JSON, hashed.
    static func encodedCacheKey(for layout: SphericalLayout) -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        encoder.nonConformingFloatEncodingStrategy = .convertToString(
            positiveInfinity: "Infinity", negativeInfinity: "-Infinity", nan: "NaN"
        )
        guard let data = try? encoder.encode(layout) else { return stillKeyVersion + ":invalid-layout" }
        return stillKeyVersion + ":" + SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }
}

/// The still keys of the layouts in use, each encoded once. A lookup hashes
/// and compares the layout — far cheaper than encoding and digesting it. The
/// layouts in use at once are the open files', so a small table is enough;
/// when it is full the layout used longest ago makes room rather than the
/// whole table. The recency list is a plain array: at this size a scan costs
/// less than the hashing it saves.
nonisolated final class SphericalStillKeyMemo: Sendable {
    static let shared = SphericalStillKeyMemo()

    private struct State {
        var keys: [SphericalLayout: String] = [:]
        /// The layouts of `keys`, least recently used first.
        var recency: [SphericalLayout] = []
        var encodingCount = 0

        /// `layout` is now the most recently used.
        mutating func touch(_ layout: SphericalLayout) {
            guard let index = recency.lastIndex(of: layout) else { return }
            recency.append(recency.remove(at: index))
        }
    }

    private let capacity: Int
    private let state = Mutex(State())

    init(capacity: Int = 32) {
        self.capacity = max(1, capacity)
    }

    func key(for layout: SphericalLayout) -> String {
        let known: String? = state.withLock { state in
            guard let known = state.keys[layout] else { return nil }
            state.touch(layout)
            return known
        }
        if let known { return known }
        // Encoded outside the lock; two callers racing on a new layout both
        // encode it once and store the same key.
        let key = SphericalFrameSpec.encodedCacheKey(for: layout)
        let capacity = capacity
        state.withLock { state in
            state.encodingCount += 1
            if state.keys[layout] == nil {
                if state.keys.count >= capacity, !state.recency.isEmpty {
                    state.keys[state.recency.removeFirst()] = nil
                }
                state.keys[layout] = key
                state.recency.append(layout)
            } else {
                state.touch(layout)
            }
        }
        return key
    }

    /// How many keys this memo has encoded (tests).
    var encodings: Int {
        state.withLock { $0.encodingCount }
    }

    /// How many layouts it holds (tests).
    var count: Int {
        state.withLock { $0.keys.count }
    }
}
