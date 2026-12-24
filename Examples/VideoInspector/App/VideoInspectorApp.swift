//
//  VideoInspectorApp.swift
//  VideoInspector
//
//  An example of Trimly360Kit: open a video, see what the library finds in it,
//  look around in the picture.
//

import SwiftUI

@main
struct VideoInspectorApp: App {
    @State private var inspector = Inspector()

    var body: some Scene {
        WindowGroup {
            ContentView(inspector: inspector)
        }
        #if os(macOS)
        .defaultSize(width: 720, height: 900)
        #endif
    }
}
