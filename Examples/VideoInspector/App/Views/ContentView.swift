//
//  ContentView.swift
//  VideoInspector
//
//  The picture on top, what is known about the file below it.
//

import SwiftUI
import Trimly360Kit
import UniformTypeIdentifiers

struct ContentView: View {
    let inspector: Inspector
    @State private var isChoosingFile = false

    var body: some View {
        VStack(spacing: 0) {
            if let player = inspector.player {
                PlayerView(player: player)
            }
            Form {
                Section {
                    Button("Open Video…") { isChoosingFile = true }
                    if let file = inspector.file {
                        LabeledContent("File", value: file.url.lastPathComponent)
                    }
                    if let failure = inspector.failure {
                        Text(failure).foregroundStyle(.red)
                    }
                }
                if let video = inspector.video {
                    FileFacts(inspection: video.inspection, currentView: inspector.player?.view)
                    if let layout = video.inspection.layout {
                        TelemetryView(inspector: inspector, layout: layout)
                    }
                }
                if let thumbnail = inspector.thumbnail {
                    Section("Thumbnail") {
                        Image(decorative: thumbnail, scale: 1)
                            .resizable()
                            .scaledToFit()
                            .frame(maxHeight: 144)
                    }
                }
            }
            .formStyle(.grouped)
            // Another file starts with nothing revealed.
            .id(inspector.file?.url)
        }
        // Raw recordings have extensions the system declares no movie type for.
        .fileImporter(isPresented: $isChoosingFile, allowedContentTypes: [.data]) { result in
            if case let .success(url) = result { inspector.open(url) }
        }
    }
}
