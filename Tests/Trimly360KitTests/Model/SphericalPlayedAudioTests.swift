//
//  SphericalPlayedAudioTests.swift
//  Trimly360KitTests
//
//  Which audio tracks a player is heard on, for the cases a host's own
//  analysis of the sound must agree with. A host cannot make a
//  `SphericalAudioTrack`, so it checks its side against the same table.
//

import Testing
@testable import Trimly360Kit

@Suite struct SphericalPlayedAudioTests {
    @Test("the enabled tracks among those playback keeps")
    func heardTracks() {
        let cases: [(tracks: [SphericalAudioTrack], heard: [Int32])] = [
            ([SphericalAudioTrack(trackID: 2, isAmbisonic: false), SphericalAudioTrack(trackID: 7, isAmbisonic: true)], [2]),
            ([SphericalAudioTrack(trackID: 7, isAmbisonic: true)], [7]),
            ([SphericalAudioTrack(trackID: 2, isAmbisonic: false, isEnabled: false), SphericalAudioTrack(trackID: 7, isAmbisonic: true)], [7]),
            ([SphericalAudioTrack(trackID: 2, isAmbisonic: false), SphericalAudioTrack(trackID: 3, isAmbisonic: false)], [2, 3]),
        ]
        for (tracks, heard) in cases {
            let kept = Set(SphericalComposition.keptAudioTrackIDs(tracks, for: .played))
            #expect(tracks.filter { kept.contains($0.trackID) && $0.isEnabled }.map(\.trackID) == heard, "\(tracks)")
        }
    }
}
