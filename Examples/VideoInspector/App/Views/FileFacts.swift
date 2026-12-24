//
//  FileFacts.swift
//  VideoInspector
//
//  What probing found: the verdict and its reason, the tracks, the projection,
//  the lens calibration, and where a direction of the sphere is in the file.
//

import SwiftUI
import Trimly360Kit

struct FileFacts: View {
    let inspection: SphericalInspection
    /// Where the player looks; nil without one.
    let currentView: SphericalView?
    /// A serial number identifies one person's camera, so it is shown only when
    /// asked for.
    @State private var showsSerial = false

    var body: some View {
        Section("Verdict") {
            LabeledContent("Outcome", value: inspection.outcome.words)
            if let format = inspection.rawFormatHint {
                LabeledContent("Read by the rules for", value: format.rawValue)
            }
        }
        if let request = inspection.request {
            Section("Video tracks") {
                ForEach(request.videoTracks, id: \.id) { track in
                    LabeledContent("Track \(track.id)", value: "\(track.width) × \(track.height)")
                }
                if let projection = request.declaredProjection {
                    LabeledContent("Declared projection", value: projection.rawValue)
                }
            }
        }
        if let layout = inspection.layout {
            projection(of: layout)
            if let tracks = inspection.request?.videoTracks,
               let sampler = SphericalSampler(layout: layout, tracks: tracks) {
                directions(sampler)
            }
        }
    }

    @ViewBuilder
    private func projection(of layout: SphericalLayout) -> some View {
        Section("Projection") {
            switch layout {
            case let .dualFisheye(source, calibration):
                LabeledContent("Lenses", value: source.words)
                LabeledContent("Camera", value: calibration.cameraModel ?? "not named")
                LabeledContent("Lens model", value: calibration.model.rawValue)
                LabeledContent("Calibration from", value: calibration.source.words)
                LabeledContent("Levelled by", value: calibration.gravity == .imu ? "motion sensors" : "nothing")
                ForEach(calibration.lenses.indices, id: \.self) { index in
                    LabeledContent("Lens \(index) centre", value: centre(calibration.lenses[index]))
                    if let rect = calibration.frameRect(ofLens: index) {
                        LabeledContent("Lens \(index) frame on the canvas", value: words(rect))
                    }
                }
                serial(calibration.serial)
            case let .goProEAC(geometry, faceTracks):
                LabeledContent("Cube faces", value: "\(geometry.face) px, \(geometry.overlap) px overlap")
                LabeledContent("Tracks", value: "\(faceTracks.first) and \(faceTracks.second)")
                LabeledContent("Levelled by", value: geometry.startDown == nil ? "nothing" : "gravity")
            case let .equirectangular(bounds):
                LabeledContent("Equirectangular", value: bounds == .full ? "whole sphere" : "cropped")
                if bounds != .full {
                    LabeledContent("Cropped left and right", value: "\(bounds.left) and \(bounds.right)")
                    LabeledContent("Cropped top and bottom", value: "\(bounds.top) and \(bounds.bottom)")
                }
            }
        }
    }

    @ViewBuilder
    private func serial(_ serial: String?) -> some View {
        if let serial {
            if showsSerial {
                LabeledContent("Serial number", value: serial)
            } else {
                Button("Show Serial Number") { showsSerial = true }
            }
        }
    }

    /// The source pixels behind a few directions, levelled as the layout is.
    private func directions(_ sampler: SphericalSampler) -> some View {
        let names = ["Front", "Back", "Left", "Right", "Up", "Down"]
        return Section("Where a direction is in the file") {
            if let currentView {
                LabeledContent("Middle of the picture", value: words(sampler, at: currentView))
            }
            ForEach(Array(zip(names, SphericalView.presets)), id: \.0) { name, view in
                LabeledContent(name, value: words(sampler, at: view))
            }
        }
    }

    private func words(_ sampler: SphericalSampler, at view: SphericalView) -> String {
        // The view frame has x to the right, y down and z forward.
        let yaw = view.yawDegrees * .pi / 180, pitch = view.pitchDegrees * .pi / 180
        let direction = (Mat3.rotationY(yaw) * Mat3.rotationX(pitch)).apply(Vec3(0, 0, 1))
        let samples = sampler.samples(for: direction)
        guard !samples.isEmpty else { return "not covered" }
        return samples.map {
            "track \($0.trackID) (\(Int($0.x)), \(Int($0.y))) \(Int(($0.weight * 100).rounded())) %"
        }
        .joined(separator: "\n")
    }

    private func centre(_ lens: Lens) -> String {
        "(\(Int(lens.cx)), \(Int(lens.cy)))"
    }

    private func words(_ rect: CanvasRect) -> String {
        "\(Int(rect.width)) × \(Int(rect.height)) at (\(Int(rect.x)), \(Int(rect.y)))"
    }
}
