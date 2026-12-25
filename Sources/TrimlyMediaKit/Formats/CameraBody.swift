//
//  CameraBody.swift
//  TrimlyMediaKit
//
//  Which camera made a recording: one physical camera, by the serial number it
//  writes into its files. Read together with the log profile (`ColorProfile/`),
//  from the same bytes. A model name is not enough, two people can own the same
//  one, so a file without a serial number has no body.
//
//  Where the number is, and that it stays the same, measured per camera:
//  - DJI, field 5 of the clip header in the first `djmd` sample (1-1-5): 14
//    characters on an Osmo Action 5 Pro and an Osmo 360, 20 on a DJI Flip; the
//    same in every recording of a camera, also after a firmware update. The
//    header is common to DJI's products, unlike the colour mode: ExifTool lists
//    the number at 1-1-5 for every product it knows it for. A copy trimmed by
//    another tool has no `djmd` track.
//  - GoPro, `CASN` of the "Global Settings" device: the same in all chapters and
//    recordings of a HERO9, another in a MAX. The `CAME` atom, 16 bytes, is as
//    constant, and stands in for a file without `CASN`.
//  - Insta360, field 1 of the trailer's metadata: the same in the recordings of
//    an X5 and in their LRV proxies.
//
//  A serial number identifies a person's camera. The library never logs it.
//
//  Pure logic: Foundation only.
//

import Foundation

/// One physical camera. Two values are equal when they name the same camera.
///
/// The serial number identifies a person's camera: keep it out of logs, reports
/// and anything that is shared.
public nonisolated struct CameraBody: Hashable, Sendable {
    /// Who made a camera.
    public enum Maker: String, Sendable {
        /// DJI, Osmo cameras and drones alike.
        case dji
        /// GoPro.
        case goPro
        /// Insta360.
        case insta360
    }

    /// Who made the camera.
    public let maker: Maker
    /// The serial number as the camera writes it. For a GoPro known by its
    /// `CAME` atom only, `CAME-` and the atom in hexadecimal digits.
    public let serial: String
    /// The camera's name for itself, for display; nil when the file has none.
    /// Not part of its identity.
    public let model: String?

    /// Shorter than any seen (14); longer is not a serial number.
    private static let plausibleLength = 8...64
    /// A placeholder repeats itself ("0000000001").
    private static let minimumDistinctCharacters = 4

    /// Nil for a serial number that cannot tell two cameras apart: empty,
    /// a placeholder, or damaged.
    package init?(maker: Maker, serial: String, model: String?) {
        let serial = Self.trimmed(serial)
        guard Self.plausibleLength.contains(serial.utf8.count),
              serial.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-") }),
              Set(serial).count >= Self.minimumDistinctCharacters else { return nil }
        self.maker = maker
        self.serial = serial
        self.model = model.map(Self.trimmed).flatMap { $0.isEmpty ? nil : $0 }
    }

    /// The camera of a GoPro recording whose settings name no serial number
    /// (``GoProColorProfile/recording(settings:)`` gives no body then).
    ///
    /// Never equal to a body read from the settings: that two spellings are one
    /// camera is not known, so it is not claimed.
    ///
    /// - Parameter goProCameraID: The payload of the `CAME` box in the movie's
    ///   user data (`moov/udta/CAME`), without the box header.
    /// - Returns: Nil when it is too short, or a placeholder.
    public init?(goProCameraID: Data) {
        self.init(maker: .goPro, serial: "CAME-" + goProCameraID.map { String(format: "%02X", $0) }.joined(), model: nil)
        guard goProCameraID.count >= 8, Set(goProCameraID).count >= Self.minimumDistinctCharacters else { return nil }
    }

    public static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.maker == rhs.maker && lhs.serial == rhs.serial
    }

    public func hash(into hasher: inout Hasher) {
        hasher.combine(maker)
        hasher.combine(serial)
    }

    private static func trimmed(_ text: String) -> String {
        text.trimmingCharacters(in: CharacterSet(charactersIn: "\0").union(.whitespacesAndNewlines))
    }
}
