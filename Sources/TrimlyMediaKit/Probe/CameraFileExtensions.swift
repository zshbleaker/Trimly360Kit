//
//  CameraFileExtensions.swift
//  TrimlyMediaKit
//
//  The file extensions of the raw recordings the library reads. The extension
//  chooses which camera's rules a file is read by, and nothing is guessed from
//  the content: a file with the wrong extension is read by the wrong rules.
//

import Foundation

/// The raw recording of a 360° camera, by its file extension.
public nonisolated enum RawSphericalFormat: String, Codable, Hashable, Sendable {
    /// Insta360, `.insv`.
    case insta360
    /// DJI Osmo 360, `.osv`.
    case dji
    /// GoPro MAX and MAX 2, `.360`.
    case goPro
}

/// Which file extensions name a raw 360° recording.
public nonisolated enum CameraFileExtensions {
    /// The raw extensions, lower case and without a dot: Insta360 `insv`, DJI
    /// `osv`, GoPro `360`.
    public static let raw: Set<String> = ["insv", "osv", "360"]

    /// What raw 360° file an extension names, case aside; nil for anything
    /// else: the `.lrv` / `.lrf` proxies, the `.36p` photos, `.insp`, MP4.
    package static func rawFormat(pathExtension: String) -> RawSphericalFormat? {
        switch pathExtension.lowercased() {
        case "insv": .insta360
        case "osv": .dji
        case "360": .goPro
        default: nil
        }
    }

    /// Whether `pathExtension` (no leading dot, any case) names a raw 360°
    /// recording. Proxies, photos and stitched MP4 files do not count.
    public static func isRaw360(pathExtension: String) -> Bool {
        rawFormat(pathExtension: pathExtension) != nil
    }
}
