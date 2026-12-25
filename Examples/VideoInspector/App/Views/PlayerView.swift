//
//  PlayerView.swift
//  VideoInspector
//
//  The picture with its gestures, and a transport under it. Drag to look around,
//  pinch or scroll to zoom, double-tap to look ahead again.
//

import AVFoundation
import SwiftUI
import Trimly360Kit

struct PlayerView: View {
    let player: SphericalPlayer
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        VStack(spacing: 8) {
            PlayerSurface(player: player, isSuspended: scenePhase == .background)
                .overlay {
                    // The gestures sit on a layer of SwiftUI's own over the picture.
                    Color.clear
                        .contentShape(Rectangle())
                        .sphericalLookGestures(
                            enabled: true, session: player.lookSession, context: player.sphericalLookContext
                        )
                }
                .aspectRatio(16.0 / 9, contentMode: .fit)
                .background(.black)
            HStack {
                Button(player.isPlaying ? "Pause" : "Play") { player.togglePlaying() }
                Slider(
                    value: Binding(get: { player.seconds }, set: { player.seek(to: $0) }),
                    in: 0...max(player.duration, 0.1)
                )
                Text(player.seconds, format: .number.precision(.fractionLength(1))).monospacedDigit()
            }
            .padding([.horizontal, .bottom], 8)
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .background { player.player.pause() }
        }
    }
}
