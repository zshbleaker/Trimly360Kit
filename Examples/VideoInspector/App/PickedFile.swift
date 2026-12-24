//
//  PickedFile.swift
//  VideoInspector
//
//  A file from the file picker is outside of the app's sandbox. The access to it
//  has to be started, and has to last as long as anything reads the file: the
//  player while it plays, and the telemetry read later. So the access belongs to
//  an object, and whoever reads the file holds on to it.
//

import Foundation

nonisolated final class PickedFile: Sendable {
    let url: URL
    private let isScoped: Bool

    init(url: URL) {
        self.url = url
        isScoped = url.startAccessingSecurityScopedResource()
    }

    deinit {
        if isScoped { url.stopAccessingSecurityScopedResource() }
    }
}
