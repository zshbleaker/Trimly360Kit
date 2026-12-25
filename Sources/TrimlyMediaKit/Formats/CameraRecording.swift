//
//  CameraRecording.swift
//  TrimlyMediaKit
//
//  The answer of the three colour profile readers, which find the camera in the
//  bytes they read anyway.
//

/// What a camera's own metadata says about a recording, from one read of it.
public nonisolated struct CameraRecording<Color: Sendable>: Sendable {
    /// The camera that made it; nil when the file has no usable serial number.
    public let body: CameraBody?
    /// The log profile; nil for a recording that is not log, or whose camera
    /// does not say.
    public let color: Color?

    package init(body: CameraBody? = nil, color: Color? = nil) {
        self.body = body
        self.color = color
    }
}
