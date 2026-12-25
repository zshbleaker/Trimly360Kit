//
//  TopLevelBox.swift
//  TrimlyMediaKit
//
//  A box at the outermost level of an MP4 file, as the metadata reader lists
//  them and the writer needs them.
//

/// A top-level box of an MP4 file, located by its header.
public nonisolated struct TopLevelBox: Hashable, Sendable {
    /// The four-character type, such as "moov".
    public let type: String
    /// Where the box starts, header included, in bytes from the start of the
    /// file.
    public let offset: Int64
    /// The length of the box in bytes, header included, as the header says it;
    /// nil for a box that runs to the end of the file.
    public internal(set) var size: Int64?
    /// The length of the header in bytes: 8, or 16 with a 64-bit size.
    public let headerLength: Int
}
