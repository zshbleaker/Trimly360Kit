//
//  Inspector.swift
//  VideoInspector
//
//  What the app knows about the open file, and the calls into the library that
//  find it out.
//

import AVFoundation
import Observation
import Trimly360Kit

@Observable
final class Inspector {
    /// The telemetry is read only when somebody asks for it: it is tens of
    /// megabytes of a long recording.
    enum Telemetry {
        case notLoaded
        case loading
        case loaded(SphericalMotionData?)
        case failed(String)
    }

    private(set) var file: PickedFile?
    private(set) var video: SphericalVideo?
    private(set) var player: SphericalPlayer?
    private(set) var thumbnail: CGImage?
    private(set) var telemetry = Telemetry.notLoaded
    private(set) var failure: String?

    /// Stabilization and horizon lock, as the user chose them.
    var stabilization = SphericalStabilization.default {
        didSet { applyStabilization() }
    }

    private var opening: Task<Void, Never>?

    func open(_ url: URL) {
        close()
        let file = PickedFile(url: url)
        self.file = file
        opening = Task {
            do {
                try await load(file)
            } catch {
                // A file that was replaced by another one has nothing to say.
                if !Task.isCancelled { failure = "\(error)" }
            }
        }
    }

    private func load(_ file: PickedFile) async throws {
        // Reads a bounded part of the file and decodes nothing. A file that is
        // no 360° video is an answer, not an error.
        let video = try await SphericalVideo.open(file.url)
        try Task.checkCancellation()
        self.video = video
        guard let layout = video.inspection.layout else { return }

        // A raw recording opens as a movie only with these options.
        let asset = AVURLAsset(
            url: file.url, options: SphericalAssetProbe.assetOptions(pathExtension: file.url.pathExtension)
        )
        let player = try await SphericalPlayer(asset: asset, layout: layout)
        try Task.checkCancellation()
        self.player = player

        let thumbnail = try await SphericalStillComposition.frontThumbnail(
            from: asset, layout: layout, maximumSize: CGSize(width: 512, height: 288)
        )
        try Task.checkCancellation()
        self.thumbnail = thumbnail
    }

    private func close() {
        opening?.cancel()
        player?.close()
        player = nil
        video = nil
        thumbnail = nil
        failure = nil
        telemetry = .notLoaded
        stabilization = .default
        file = nil
    }

    func loadTelemetry() {
        guard let video, let file else { return }
        telemetry = .loading
        Task {
            // `file` is held here so that the access lasts until the read ends.
            do {
                let motion = try await video.loadMotion()
                guard self.file === file else { return }
                telemetry = .loaded(motion)
                applyStabilization()
            } catch {
                guard self.file === file else { return }
                telemetry = .failed("\(error)")
            }
        }
    }

    /// Joins the settings with the telemetry. With the default settings this is
    /// nil, except for a GoPro, whose frames are then levelled one by one.
    private func applyStabilization() {
        guard case let .loaded(motion) = telemetry, let layout = video?.inspection.layout else { return }
        player?.setMotion(SphericalMotionCorrection.resolve(stabilization, layout: layout, data: motion))
    }
}
