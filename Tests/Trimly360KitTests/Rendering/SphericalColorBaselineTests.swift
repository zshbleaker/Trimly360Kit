//
//  SphericalColorBaselineTests.swift
//  Trimly360KitTests
//
//  The rules a composition takes its colour and frame duration by, over every
//  combination of what a source may say, against frozen tables. A host that
//  grades the stitch itself checks its own rules against the same tables, so
//  that a picture without a LUT is the same whoever configures it.
//
//  To write the tables (only when a rule is meant to change):
//
//      TRIMLY_360_RECORD=1 swift test --filter SphericalColorBaselineTests
//

#if os(macOS)
import AVFoundation
import CoreImage
import Foundation
import Testing
@testable import Trimly360Kit

@Suite("360° baseline: colour and frame duration rules")
nonisolated struct SphericalColorBaselineTests {
    private func stored<Value: Codable>(_ name: String, recording value: Value) throws -> Value {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        try SphericalGolden.record(encoder.encode(value), name)
        return try JSONDecoder().decode(Value.self, from: SphericalGolden.stored(name))
    }

    // MARK: - Colour

    /// What of a configuration can be written down.
    private nonisolated struct Values: Codable, Hashable {
        var properties: [String: String]?
        var isHDR: Bool
        var isDeep: Bool
        var space: String?
    }

    /// `rows` holds an index into `values` for each combination, in the order
    /// of the nested loops below.
    private nonisolated struct Table: Codable, Equatable {
        var values: [Values] = []
        var rows: [Int] = []

        mutating func append(_ value: Values) {
            if let index = values.firstIndex(of: value) { rows.append(index); return }
            rows.append(values.count)
            values.append(value)
        }
    }

    @Test("every combination of tags, depth and codec gives the frozen configuration")
    func configurations() throws {
        let primaries: [CFString?] = [
            nil, kCVImageBufferColorPrimaries_ITU_R_709_2, kCVImageBufferColorPrimaries_SMPTE_C,
            kCVImageBufferColorPrimaries_P3_D65, kCVImageBufferColorPrimaries_ITU_R_2020, kCVImageBufferColorPrimaries_EBU_3213,
        ]
        let transfers: [CFString?] = [
            nil, kCVImageBufferTransferFunction_ITU_R_709_2, kCVImageBufferTransferFunction_sRGB,
            kCVImageBufferTransferFunction_Linear, kCVImageBufferTransferFunction_ITU_R_2100_HLG,
            kCVImageBufferTransferFunction_SMPTE_ST_2084_PQ, kCVImageBufferTransferFunction_UseGamma,
        ]
        let matrices: [CFString?] = [
            nil, kCVImageBufferYCbCrMatrix_ITU_R_709_2, kCVImageBufferYCbCrMatrix_ITU_R_601_4,
            kCVImageBufferYCbCrMatrix_ITU_R_2020, kCVImageBufferYCbCrMatrix_SMPTE_240M_1995,
        ]
        let codecs: [FourCharCode?] = [
            nil, kCMVideoCodecType_HEVC, kCMVideoCodecType_AppleProRes4444XQ, kCMVideoCodecType_AppleProRes4444,
            kCMVideoCodecType_AppleProRes422HQ, kCMVideoCodecType_AppleProRes422, kCMVideoCodecType_AppleProRes422LT,
            kCMVideoCodecType_AppleProRes422Proxy, kCMVideoCodecType_AppleProResRAWHQ, kCMVideoCodecType_AppleProResRAW,
        ]
        let budget = SphericalRenderBudget(lensTextureSizes: [CGSize(width: 256, height: 256)])
        // A tag can name Rec. 709 while Core Image renders to sRGB.
        // Compare the output and memory options exposed only by the description.
        func options(_ context: CIContext) -> String {
            context.description.replacing(/0x[0-9a-f]+/, with: "").replacing(/^<CIContext: [^>]*>/, with: "")
        }
        let spaces: [CFString: CFString] = [
            CGColorSpace.coreMedia709: CGColorSpace.sRGB,
            CGColorSpace.itur_2100_HLG: CGColorSpace.itur_2100_HLG,
            CGColorSpace.itur_2100_PQ: CGColorSpace.itur_2100_PQ,
        ]
        let expected = spaces.mapValues { output in
            options(CIContext(options: [
                .workingColorSpace: CGColorSpace(name: CGColorSpace.extendedLinearSRGB)!,
                .workingFormat: CIFormat.RGBAh,
                .outputColorSpace: CGColorSpace(name: output)!,
                .cacheIntermediates: false,
                .memoryTarget: budget.memoryTargetMegabytes,
            ]))
        }
        var checked: [ObjectIdentifier: String] = [:]
        var table = Table()
        for primary in primaries { for transfer in transfers { for matrix in matrices { for codec in codecs {
            for log in [nil, kCVImageBufferLogTransferFunction_AppleLog] { for bits in [nil, 8, 10] {
                var tags: [String: Any] = [:]
                tags[kCVImageBufferColorPrimariesKey as String] = primary as String?
                tags[kCVImageBufferTransferFunctionKey as String] = transfer as String?
                tags[kCVImageBufferYCbCrMatrixKey as String] = matrix as String?
                tags[kCVImageBufferLogTransferFunctionKey as String] = log as String?
                tags[kCMFormatDescriptionExtension_BitsPerComponent as String] = bits
                let made = SphericalRenderConfiguration.ungraded(SphericalSourceColor(extensions: tags, codecType: codec), budget: budget)
                table.append(Values(
                    properties: made.colorProperties, isHDR: made.isHDR, isDeep: made.rendersHalfFloat,
                    space: made.outputColorSpace.name as String?
                ))
                #expect(made.context.workingColorSpace?.name == CGColorSpace.extendedLinearSRGB)
                #expect(made.context.workingFormat == .RGBAh)
                #expect(made.process == nil)
                let compositor: SphericalCompositor.Type = made.isHDR ? SphericalHDRCompositor.self
                    : (made.rendersHalfFloat ? SphericalDeepCompositor.self : SphericalCompositor.self)
                #expect(SphericalCompositor.compositorClass(for: made) == compositor)
                let key = ObjectIdentifier(made.context)
                if checked[key] == nil { checked[key] = options(made.context) }
                let space = try #require(made.outputColorSpace.name)
                #expect(checked[key] == expected[space])
            } }
        } } } }
        #expect(table.rows.count == 12_600)
        #expect(table == (try stored("spherical-color-configurations.json", recording: table)))
    }

    // MARK: - Frame duration

    @Test("what a track may report gives the frozen frame duration")
    func frameDurationRule() throws {
        let durations: [CMTime?] = [
            nil, .invalid, .zero, .indefinite, .positiveInfinity, CMTime(value: -1, timescale: 30),
            CMTime(value: 1, timescale: 30), CMTime(value: 1001, timescale: 30000), CMTime(value: 1, timescale: 60),
            CMTime(value: 1, timescale: 61), CMTime(value: 300, timescale: 30000),
        ]
        let rates: [Float?] = [nil, 0, -1, 23.976, 29.97003, 30, 120, 1e-5, 1e7, .infinity]
        let a = CMTime(value: 1001, timescale: 30000), b = CMTime(value: 1, timescale: 30), c = CMTime(value: 1, timescale: 100)
        var table: [[Int64]] = []
        for shortest in durations { for rate in rates { for samples in [[], [c, a, a], [a, b], [b, a, c], [.zero, .invalid], [.zero, c]] {
            let duration = SphericalFrameTiming.frameDuration(shortest: shortest, rate: rate, samples: samples)
            table.append(duration.map { [$0.value, Int64($0.timescale)] } ?? [])
        } } }
        #expect(table.count == 660)
        #expect(table == (try stored("spherical-frame-durations.json", recording: table)))
    }
}
#endif
