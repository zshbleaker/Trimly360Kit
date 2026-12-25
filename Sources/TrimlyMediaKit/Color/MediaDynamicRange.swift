import CoreGraphics

/// The dynamic range of a source, or the encoding a LUT writes.
///
/// The raw values and the `Codable` form ("sdr", "hlg", "pq") are stable, so
/// they can be stored.
public nonisolated enum MediaDynamicRange: String, Codable, CaseIterable, Sendable, Equatable {
    /// Rec. 709 or another standard-range encoding. Camera log counts as SDR:
    /// it has no HDR transfer function.
    case sdr
    /// BT.2100 HLG.
    case hlg
    /// BT.2100 PQ (SMPTE ST 2084).
    case pq
}

nonisolated extension MediaDynamicRange {
    /// The dynamic range a bitmap's colour space encodes: `.hlg` or `.pq` for
    /// a space with a BT.2100 transfer function, `.sdr` for everything else,
    /// extended-range spaces and `nil` included.
    public static func classify(colorSpace: CGColorSpace?) -> MediaDynamicRange {
        // Both transfer functions have several tagged variants
        // (`itur_2100_HLG`, `displayP3_HLG`, …), so the name is searched
        // rather than every space listed.
        guard let colorSpace, CGColorSpaceUsesITUR_2100TF(colorSpace) else { return .sdr }
        let name = (colorSpace.name as String?) ?? ""
        if name.contains("HLG") { return .hlg }
        if name.contains("PQ") { return .pq }
        return .sdr
    }
}
