import AVFoundation
import CoreMedia
import Foundation
import SwiftUI
import UIKit
import Testing
@testable import IPTVPlayer_iOS
import IPTVPlayback
import IPTVModels
import VLCKit

/// H4 (B-930 D1): Spurliste und Wahl der echten Engine unter VLCKit 3.7.4 (B-810). Der Film hat
/// zwei Tonspuren und keine Untertitel.
@Suite(.serialized) struct VLCTrackCharacterizationHostedTests {
    private func makeMovie(_ name: String, seconds: Int = 8) async throws -> URL {
        try await ArchiveTestMovie.make(name: name, seconds: seconds, secondAudioTrack: true)
    }

    @MainActor
    @Test func tonspurenErscheinenNachDemStart() async throws {
        let file = try await makeMovie("h4-spuren")
        defer { try? FileManager.default.removeItem(at: file) }
        let rig = EngineRig()
        defer { rig.stop() }

        rig.engine.load(EngineRig.movie(file))
        // Vor dem Start kennt VLC keine Spur: weder Liste noch Wahl.
        #expect(rig.engine.audioTracks.isEmpty)
        #expect(rig.engine.currentAudioSelection == .unknown)
        rig.engine.play()
        #expect(await rig.waitUntil(20) { rig.engine.audioTracks.count == 2 },
                "Tonspuren: \(rig.engine.audioTracks), Zustände: \(rig.log.states)")

        let ids = rig.engine.audioTracks.map(\.id)
        #expect(Set(ids).count == 2)
        #expect(!ids.contains("-1"), "die „Disable“-Pseudospur gehört nicht in die Liste")
        // Die gewählte Spur ist eine der gelisteten — als Text, nicht als Sonderwert.
        #expect(await rig.waitUntil(10) { rig.engine.currentAudioSelection.trackID != nil },
                "keine Wahl: \(rig.engine.currentAudioSelection)")
        #expect(ids.contains(rig.engine.currentAudioSelection.trackID ?? ""))
        // Keine Untertitel im Film: Liste leer, Wahl ausdrücklich „aus“.
        #expect(rig.engine.subtitleTracks.isEmpty)
        #expect(rig.engine.currentSubtitleSelection == .off)
    }

    /// Eine Spurprobe am Player-Abbau (`.stopping`/`.stopped`) darf nur übersprungen werden, wenn der
    /// Abspielstand das natürliche Ende der bekannten Fixture-Länge belegt — nicht bei einem vorzeitigen Stopp.
    static func isNaturalEndTeardown(
        playerState: VLCMediaPlayerState?, lastPosition: TimeInterval, expectedDuration: TimeInterval
    ) -> Bool {
        guard playerState == .stopping || playerState == .stopped else { return false }
        return lastPosition >= expectedDuration - 1.0
    }

    @MainActor
    @Test func eineGewaehlteTonspurBleibtBisZumEnde() async throws {
        let movieSeconds: TimeInterval = 6
        let file = try await makeMovie("h4-wahl", seconds: Int(movieSeconds))
        defer { try? FileManager.default.removeItem(at: file) }
        let rig = EngineRig()
        defer { rig.stop() }

        rig.engine.load(EngineRig.movie(file))
        rig.engine.play()
        #expect(await rig.waitUntil(20) { rig.engine.audioTracks.count == 2 && rig.engine.state == .playing
            && rig.engine.currentAudioSelection.trackID != nil })
        let current = try #require(rig.engine.currentAudioSelection.trackID)
        let other = try #require(rig.engine.audioTracks.first { $0.id != current })

        rig.engine.setAudioTrack(other.id)
        #expect(await rig.waitUntil(5) { rig.engine.currentAudioSelection == .track(other.id) },
                "Wahl kommt nicht an: \(rig.engine.currentAudioSelection)")

        // Solange gespielt wird, bleibt die Wahl — auch über Puffern und die Nachzügler-Meldungen.
        var abweichungen: [TrackSelection] = []
        var proben = 0
        var maxPosition: TimeInterval = 0
        let deadline = ContinuousClock.now + .seconds(30)
        while ContinuousClock.now < deadline, rig.engine.state != .ended {
            let currentPosition = max(
                rig.engine.playbackTime?.position ?? 0,
                rig.engine.run.confirmedSeconds ?? 0
            )
            maxPosition = max(maxPosition, currentPosition)
            // Das Ende kann VLC bereits erreicht haben, bevor die Engine es meldet.
            // Nur bei belegtem natürlichem Auslauf darf die letzte Spurprobe beim Abbau entfallen.
            if rig.engine.state == .playing {
                let selection = rig.engine.currentAudioSelection
                let state = rig.engine.player?.state
                if !Self.isNaturalEndTeardown(
                    playerState: state, lastPosition: maxPosition, expectedDuration: movieSeconds
                ) {
                    proben += 1
                    if selection != .track(other.id) { abweichungen.append(selection) }
                }
            }
            try? await Task.sleep(for: .milliseconds(100))
        }
        maxPosition = max(maxPosition, rig.engine.run.confirmedSeconds ?? 0)
        #expect(rig.engine.state == .ended, "Der Film endete nicht: \(rig.log.states)")
        #expect(maxPosition >= movieSeconds - 1.0, "Vorzeitiger Stopp bei \(maxPosition) s statt ~\(movieSeconds) s")
        #expect(proben > 0, "Keine Tonspurprobe während der Wiedergabe")
        #expect(abweichungen.isEmpty, "Die Wahl wechselte während der Wiedergabe: \(abweichungen)")
    }

    @Test func vorzeitigerStoppWirdNichtAlsNatuerlichesEndeVerworfen() {
        #expect(!Self.isNaturalEndTeardown(playerState: .stopping, lastPosition: 2.0, expectedDuration: 6.0))
        #expect(!Self.isNaturalEndTeardown(playerState: .stopped, lastPosition: 4.5, expectedDuration: 6.0))
        #expect(!Self.isNaturalEndTeardown(playerState: .playing, lastPosition: 5.8, expectedDuration: 6.0))
        #expect(Self.isNaturalEndTeardown(playerState: .stopping, lastPosition: 5.2, expectedDuration: 6.0))
        #expect(Self.isNaturalEndTeardown(playerState: .stopped, lastPosition: 6.0, expectedDuration: 6.0))
    }

    @MainActor
    @Test func neuesLadenSetztDieWahlZurueck() async throws {
        let file = try await makeMovie("h4-neu")
        defer { try? FileManager.default.removeItem(at: file) }
        let rig = EngineRig()
        defer { rig.stop() }

        rig.engine.load(EngineRig.movie(file))
        rig.engine.play()
        #expect(await rig.waitUntil(20) {
            rig.engine.audioTracks.count == 2 && rig.engine.currentAudioSelection.trackID != nil
        })
        let vorgabe = rig.engine.currentAudioSelection
        let other = try #require(rig.engine.audioTracks.first { .track($0.id) != vorgabe })
        rig.engine.setAudioTrack(other.id)
        #expect(await rig.waitUntil(5) { rig.engine.currentAudioSelection == .track(other.id) })

        // Derselbe Titel noch einmal: neuer Player, die manuelle Wahl gilt nicht mehr.
        rig.engine.load(EngineRig.movie(file, id: "b930-film-2"))
        #expect(rig.engine.audioTracks.isEmpty)
        #expect(rig.engine.currentAudioSelection == .unknown)
        rig.engine.play()
        #expect(await rig.waitUntil(20) { rig.engine.audioTracks.count == 2 && rig.engine.currentAudioSelection.trackID != nil })
        #expect(rig.engine.currentAudioSelection == vorgabe,
                "Nach dem Neuladen gilt die Vorgabe \(vorgabe), nicht die alte Wahl; jetzt \(rig.engine.currentAudioSelection)")
    }

    /// B-930 D2-3: Nach einem Neuansatz stellt der `TrackRestorePlan` die gemerkte Tonspur wieder her —
    /// sobald sie in der Liste steht. Der Neuansatz wird hier über den Wunsch nachgestellt, den er beim
    /// Öffnen hinterlässt (`pendingStallRestore`).
    @MainActor
    @Test func eineGemerkteTonspurKommtNachDemNeuansatzZurueck() async throws {
        let file = try await makeMovie("h4-restore")
        defer { try? FileManager.default.removeItem(at: file) }
        let rig = EngineRig()
        defer { rig.stop() }

        rig.engine.load(EngineRig.movie(file))
        rig.engine.play()
        #expect(await rig.waitUntil(20) { rig.engine.audioTracks.count == 2 && rig.engine.currentAudioSelection.trackID != nil })
        let vorgabe = rig.engine.currentAudioSelection
        let wanted = try #require(rig.engine.audioTracks.first { .track($0.id) != vorgabe })

        rig.engine.load(EngineRig.movie(file, id: "b930-restore-2"))
        rig.engine.didApplyPreferredAudio = true
        rig.engine.pendingStallRestore = StallRestore(rate: .normal, audio: .track(wanted.id), subtitle: .off)
        rig.engine.play()
        #expect(await rig.waitUntil(20) { rig.engine.currentAudioSelection == .track(wanted.id) },
                "Die gemerkte Spur kam nicht zurück: \(rig.engine.currentAudioSelection), Liste \(rig.engine.audioTracks)")
        #expect(!rig.engine.run.trackRestore.isArmed, "Der Plan endet mit dem Erfolg")
    }

    /// Eine bewusste Wahl beendet den Wunsch: Der Plan stellt nie etwas gegen sie wieder her.
    @MainActor
    @Test func eineNutzerwahlBeendetDenWiederherstellungsplan() async throws {
        let file = try await makeMovie("h4-nutzerwahl")
        defer { try? FileManager.default.removeItem(at: file) }
        let rig = EngineRig()
        defer { rig.stop() }

        rig.engine.load(EngineRig.movie(file))
        rig.engine.play()
        #expect(await rig.waitUntil(20) { rig.engine.audioTracks.count == 2 && rig.engine.currentAudioSelection.trackID != nil })
        let ids = rig.engine.audioTracks.map(\.id)
        rig.engine.run.trackRestore.arm(audio: .track("gibt-es-nicht"), subtitle: .track("auch-nicht"), epoch: rig.engine.gate.activeEpoch)
        #expect(rig.engine.run.trackRestore.isArmed)
        rig.engine.setAudioTrack(ids[0])
        rig.engine.setSubtitleTrack(nil)
        #expect(!rig.engine.run.trackRestore.isArmed, "Die Nutzerwahl beendet beide Wünsche")
    }
}
