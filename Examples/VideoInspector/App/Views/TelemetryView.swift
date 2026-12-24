//
//  TelemetryView.swift
//  VideoInspector
//
//  The attitude and gravity of a raw recording, read on demand, and what they
//  do to the picture.
//

import simd
import SwiftUI
import Trimly360Kit

struct TelemetryView: View {
    @Bindable var inspector: Inspector
    let layout: SphericalLayout

    var body: some View {
        Section("Telemetry") {
            // Reads nothing: it says whether reading is worth it.
            if !SphericalMotionReader.mayHaveMotion(layout) {
                Text("This kind of file records none.")
            } else {
                switch inspector.telemetry {
                case .notLoaded:
                    Button("Load Telemetry") { inspector.loadTelemetry() }
                case .loading:
                    ProgressView()
                case let .failed(failure):
                    Text(failure).foregroundStyle(.red)
                case .loaded(nil):
                    Text("The file has none that can be used.")
                case let .loaded(motion?):
                    values(motion)
                }
            }
        }
    }

    @ViewBuilder
    private func values(_ motion: SphericalMotionData) -> some View {
        if let track = motion.track {
            LabeledContent("Attitude samples", value: "\(track.samples.count)")
            LabeledContent("Covers", value: span(track.startTime, track.endTime))
            if track.isTruncated {
                Text("The recording was too long: the end was not read.")
            }
            // Seconds on the clock of the source video.
            if let seconds = inspector.player?.seconds, let attitude = track.attitudeIfCovered(at: seconds) {
                LabeledContent("Attitude now (x, y, z, w)", value: words(attitude))
            }
        }
        if let gravity = motion.gravity {
            LabeledContent("Gravity samples", value: "\(gravity.samples.count)")
        }
        Toggle("Stabilize", isOn: $inspector.stabilization.stabilize)
            .disabled(!motion.hasAttitude)
        Toggle(
            "Lock the horizon",
            isOn: Binding(
                get: { inspector.stabilization.resolvedHorizonLock(for: layout) },
                set: { inspector.stabilization.horizonLock = $0 }
            )
        )
        .disabled(!motion.hasAttitude && motion.gravity == nil)
    }

    private func span(_ start: Double, _ end: Double) -> String {
        "\(start.formatted(.number.precision(.fractionLength(1)))) s to \(end.formatted(.number.precision(.fractionLength(1)))) s"
    }

    private func words(_ attitude: simd_quatd) -> String {
        let vector = attitude.vector
        return [vector.x, vector.y, vector.z, vector.w]
            .map { $0.formatted(.number.precision(.fractionLength(3))) }
            .joined(separator: ", ")
    }
}
