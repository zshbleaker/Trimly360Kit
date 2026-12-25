//
//  SphericalKernelBaselineTests.swift
//  Trimly360KitTests
//
//  Every number the GPU stitch is handed, for one layout of each kind: a
//  reframed viewport and the whole sphere, level and under a motion
//  correction read from the synthetic telemetry. `outputs` lists the kernel's
//  arguments in order (a scalar as a list of one). Numbers are compared to
//  1e-12, relative above 1.
//

#if os(macOS)
@_spi(Trimly360Kit) import TrimlyMediaKit
import Foundation
import Testing
@testable import Trimly360Kit

@Suite("360° baseline: kernel arguments")
nonisolated struct SphericalKernelBaselineTests {
    private nonisolated struct Frozen: Codable {
        var function: String
        var textureTrackIDs: [Int32?]
        var outputs: [String: [[Double]]]
    }

    nonisolated struct Kind: Sendable, CustomTestStringConvertible {
        let input: String
        /// The file the corrections' telemetry is read from; nil when there is none.
        let motion: Data?
        /// Between two differing samples of the telemetry, so the value is interpolated.
        var seconds = 0.3456
        var testDescription: String { input }
    }

    static let kinds: [Kind] = [
        .init(input: "insta360-imu-two-tracks", motion: SphericalBaselineInput.insta360Motion),
        .init(input: "insta360-v3-side-by-side", motion: SphericalBaselineInput.insta360Motion),
        // No gravity in these files, so no telemetry to correct by.
        .init(input: "insta360-v6-two-tracks", motion: nil),
        .init(input: "insta360-v1-two-tracks", motion: nil),
        .init(input: "dji-camd-djmd", motion: SphericalBaselineInput.djiFile(camd: true, frames: 20)),
        .init(input: "gopro-grav", motion: SphericalBaselineInput.goProGravity, seconds: 0.7345),
        .init(input: "stitched-cropped", motion: nil),
    ]

    @Test("a layout's kernel takes the frozen arguments", arguments: kinds)
    func arguments(_ kind: Kind) throws {
        let layout = try #require(try SphericalBaselineInput.named(kind.input).layout())
        let parameters = SphericalKernelParameters(layout: layout)

        var corrections: [(String, SphericalMotionCorrection?)] = [("", nil)]
        if let bytes = kind.motion {
            let data = try #require(try SphericalMotionReader.read(MediaDataSource(bytes), layout: layout))
            let tracked = try #require(SphericalMotionCorrection.resolve(
                .init(stabilize: true, horizonLock: true), layout: layout, data: data
            ))
            #expect(tracked.mode == .tracked(stabilize: true, horizonLock: true))
            corrections.append((" tracked", tracked))
            if case .goProEAC = layout {
                let gravity = try #require(SphericalMotionCorrection.resolve(.default, layout: layout, data: data))
                #expect(gravity.mode == .gravity)
                corrections.append((" gravity", gravity))
            }
        }

        let view = SphericalView(yawDegrees: 37, pitchDegrees: -18, fovDegrees: 140)
        let projections: [(String, SphericalOutputProjection, Int, Int)] = [
            ("viewport", .viewport(view, halfWidthScale: 0.75), 1080, 1920),
            ("sphere", .equirectangular, 3840, 1920),
        ]
        var outputs: [String: [[Double]]] = [:]
        for (projectionName, projection, width, height) in projections {
            for (correctionName, correction) in corrections {
                let arguments = parameters.arguments(projection, width: width, height: height, at: kind.seconds, motion: correction)
                outputs[projectionName + correctionName] = arguments.map { argument in
                    switch argument {
                    case let .scalar(value): [value]
                    case let .vector(values): values
                    }
                }
            }
        }
        try compare(
            Frozen(function: parameters.kind.functionName, textureTrackIDs: parameters.textureTrackIDs, outputs: outputs),
            with: "spherical-kernel-\(kind.input).json"
        )
    }

    private func compare(_ actual: Frozen, with name: String) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .prettyPrinted]
        try SphericalGolden.record(encoder.encode(actual), name)
        let stored = try JSONDecoder().decode(Frozen.self, from: SphericalGolden.stored(name))
        #expect(actual.function == stored.function)
        #expect(actual.textureTrackIDs == stored.textureTrackIDs)
        #expect(Set(actual.outputs.keys) == Set(stored.outputs.keys))
        for (output, arguments) in actual.outputs {
            let expected = stored.outputs[output] ?? []
            #expect(arguments.map(\.count) == expected.map(\.count), "\(output): argument shapes")
            for (index, (values, frozen)) in zip(arguments, expected).enumerated() {
                for (value, number) in zip(values, frozen) {
                    #expect(
                        abs(value - number) <= 1e-12 * max(1, abs(number)),
                        "\(output) argument \(index): \(value) is not \(number)"
                    )
                }
            }
        }
    }
}
#endif
