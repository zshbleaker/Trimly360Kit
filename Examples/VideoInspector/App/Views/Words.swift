//
//  Words.swift
//  VideoInspector
//
//  The library has no user-facing text: what an app says about a file is the
//  app's own.
//

import Trimly360Kit

extension SphericalProbeOutcome {
    var words: String {
        switch self {
        case let .supported(layout):
            layout.cameraName ?? "360° video"
        case let .unsupported(reason):
            switch reason {
            case .rawTrackLayout: "A raw recording whose tracks fit no known layout"
            case .stereoPacking: "Stereo in one frame: not rendered"
            case .cubemap: "Cube map: not rendered"
            case .mesh: "Mesh projection: not rendered"
            case .invalidBounds: "The declared crop leaves no picture"
            }
        case .noEvidence:
            "Nothing says that this is a 360° video"
        case let .notProbed(reason):
            switch reason {
            case .unsupportedExtension: "No 360° video has this file extension"
            case .noVideoTrack: "The file has no video"
            }
        }
    }
}

extension DualFisheyeSource {
    var words: String {
        switch self {
        case let .sideBySide(trackID): "side by side in track \(trackID)"
        case let .twoTracks(lens0, lens1): "tracks \(lens0) and \(lens1)"
        }
    }
}

extension CalibrationSource {
    var words: String {
        switch self {
        case .file: "this file"
        case .cachedSerial: "another file of the camera"
        case .nominal: "typical values of the model, not of this camera"
        }
    }
}
