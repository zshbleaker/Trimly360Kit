//
//  SphericalViewSource.swift
//  Trimly360Kit
//
//  All that drawing knows of a view: which way it looks at a time, and what steadies
//  it. Clips, drafts and recordings are the business of whoever answers, which need
//  not be `LiveSphericalView`.
//

import Foundation

/// Where a picture looks, asked again for every frame.
///
/// ``LiveSphericalView`` is the one to use for a player that is turned by a gesture or
/// shows clips. Write your own where the view comes from somewhere else:
///
/// ```swift
/// /// Turns once round the horizon, whoever asks.
/// struct Turntable: SphericalViewSource {
///     let secondsPerTurn: Double
///     var motion: SphericalMotionCorrection? { nil }
///
///     func view(at seconds: Double) -> SphericalView {
///         SphericalView(yawDegrees: seconds / secondsPerTurn * 360)
///     }
/// }
/// ```
///
/// Both members are asked on the render queue, and by a preview on the main thread for
/// every refresh of the display: answer at once, from any thread. A picture that is on
/// screen while the answers change has to be drawn again, which is the player's to ask
/// for.
public nonisolated protocol SphericalViewSource: Sendable {
    /// The view at a time in seconds on the clock of the source video. It is drawn
    /// ``SphericalView/normalized``.
    func view(at seconds: Double) -> SphericalView
    /// The stabilization and horizon lock of the file. Nil for the layout's own
    /// levelling.
    var motion: SphericalMotionCorrection? { get }
}

/// A source that records what was put on screen. A preview that finds one reports each
/// frame it drew; from any other source nothing is recorded.
nonisolated protocol SphericalShownViewRecorder: SphericalViewSource {
    /// The inputs of an asynchronous draw, and the recording it can contribute to: nil
    /// while nothing is recorded.
    func previewState(at seconds: Double) -> (view: SphericalView, motion: SphericalMotionCorrection?, recordingID: Int?)
    /// The frame of `seconds` was shown through `view`, by a draw that began in the
    /// recording `recordingID`.
    func recordShown(_ view: SphericalView, at seconds: Double, recordingID: Int?)
}
