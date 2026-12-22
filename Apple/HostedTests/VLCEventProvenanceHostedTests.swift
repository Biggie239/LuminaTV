import Foundation
import Network
import os
import Testing
import UIKit
import IPTVModels
import IPTVPlayback
import VLCKit
@testable import IPTVPlayer_iOS

// MARK: - B-930 D2-2: Herkunft der Ereignisse

/// **Die Schutzbedingung:** Ein VLC-Ereignis ändert nur dann Zustand, wenn sein Stempel (Epoche, Rolle)
/// für den aktiven Lauf gilt — Protokoll-Entprellung, Zähler, Uhr-Merker und Pufferkante eingeschlossen.
/// Geprüft ohne laufende Wiedergabe, wo es geht: Die Ereignisse werden gezielt eingereiht.
@Suite(.serialized) struct VLCEventProvenanceHostedTests {
    typealias Stamp = VLC4SignalTranslator.Stamp

    private func collect(_ relay: VLCPlayerEventRelay, count: Int) async -> [VLCPlayerEventRelay.StampedEvent] {
        var result: [VLCPlayerEventRelay.StampedEvent] = []
        var iterator = relay.events.makeAsyncIterator()
        while result.count < count, let next = await iterator.next() { result.append(next) }
        return result
    }

    /// Die Pufferkante der Reserve darf die erste Kante des aktiven Laufs nicht verschlucken.
    @Test func bufferEdgeOfTheStandbyRoleDoesNotSwallowTheFirstActiveEdge() async {
        let standby = Stamp(epoch: 0, role: .standby)
        let active = Stamp(epoch: 1, role: .active)
        let relay = VLCPlayerEventRelay(stamp: standby)
        relay.mediaPlayerBufferingChanged(0.2)   // Kante der Reserve (unter 1)
        relay.restamp(active)
        relay.mediaPlayerBufferingChanged(0.3)   // erste Kante des aktiven Laufs — darf nicht fehlen
        relay.finish()
        let events = await collect(relay, count: 2)
        #expect(events.map(\.stamp) == [standby, active])
        #expect(events.map(\.event) == [.buffering(0.2), .buffering(0.3)])
    }

    /// Zweiter Weg: dasselbe über zwei aktive Epochen (Replay, Medienwechsel).
    @Test func bufferEdgeOfAnOlderEpochDoesNotSwallowTheNextEpochsEdge() async {
        let first = Stamp(epoch: 1, role: .active)
        let second = Stamp(epoch: 2, role: .active)
        let relay = VLCPlayerEventRelay(stamp: first)
        relay.mediaPlayerBufferingChanged(0.2)
        relay.restamp(second)
        relay.mediaPlayerBufferingChanged(0.4)
        relay.finish()
        #expect(await collect(relay, count: 2).map(\.stamp) == [first, second])
    }

    /// Gegenprobe: Innerhalb eines Laufs und beim gleichbleibenden Stempel bleibt die Entprellung.
    @Test func bufferEdgesWithinOneRunAreStillDebounced() async {
        let stamp = Stamp(epoch: 1, role: .active)
        let relay = VLCPlayerEventRelay(stamp: stamp)
        relay.mediaPlayerBufferingChanged(0.1)
        relay.mediaPlayerBufferingChanged(0.5)   // keine neue Kante
        relay.restamp(stamp)                     // gleicher Stempel: nichts zurückgesetzt
        relay.mediaPlayerBufferingChanged(0.6)
        relay.mediaPlayerBufferingChanged(1.0)   // Kante nach oben
        relay.finish()
        #expect(await collect(relay, count: 4).map(\.event) == [.buffering(0.1), .buffering(1.0)])
    }

    @MainActor
    private func playingRig(_ name: String) async throws -> (EngineRig, URL) {
        let file = try await ArchiveTestMovie.make(name: name, seconds: 12)
        let rig = EngineRig()
        rig.engine.load(EngineRig.movie(file))
        rig.engine.play()
        #expect(await rig.waitUntil(20) { rig.engine.state == .playing }, "Kein .playing: \(rig.log.states)")
        return (rig, file)
    }

    /// Ereignisse mit fremdem Stempel ändern nichts — weder den Uhr-Merker noch die
    /// Protokoll-Entprellung noch den Stopp-Zähler.
    @MainActor
    @Test func eventsWithAForeignStampChangeNothing() async throws {
        let (rig, file) = try await playingRig("herkunft-fremd")
        defer { rig.stop(); try? FileManager.default.removeItem(at: file) }
        let relay = try #require(rig.engine.eventRelay)
        // Die Uhr läuft nachweislich (aus VLC selbst gelesen); der Merker wird danach von Hand geleert,
        // damit nur noch ein Schreibzugriff auf Grund eines Ereignisses ihn setzen könnte.
        #expect(await rig.waitUntil(10) { (rig.engine.player?.time.intValue ?? 0) > 600 })
        let epoch = rig.engine.gate.activeEpoch
        let gateBefore = rig.engine.gate
        let stoppedBefore = rig.engine.stoppedEventCount
        let loggedBefore = rig.engine.lastLoggedRawEvent
        let stateBefore = rig.engine.state
        let foreign: [Stamp] = [
            Stamp(epoch: epoch, role: .standby),      // Reserve nach der Übernahme eingereiht
            Stamp(epoch: epoch - 1, role: .active),   // Lauf vor Replay oder Medienwechsel
            Stamp(epoch: epoch + 1, role: .active)    // ein Lauf, der noch nicht begonnen hat
        ]
        for stamp in foreign {
            for event in [VLC4SignalTranslator.Event.playing, .stopping, .stopped, .paused, .error] {
                rig.engine.handleRelayEvent(.init(event: event, stamp: stamp), from: relay)
            }
        }
        #expect(rig.engine.gate == gateBefore, "Ein fremdes Ereignis änderte das Gate")
        #expect(rig.engine.stoppedEventCount == stoppedBefore, "Ein fremdes Ereignis zählte als Stopp")
        #expect(rig.engine.lastLoggedRawEvent == loggedBefore, "Ein fremdes Ereignis stellte die Entprellung um")
        #expect(rig.engine.state == stateBefore)
    }

    /// Auch ein gültiges Ereignis ohne neuen Beleg verändert den Lauf nicht: Spuren-Ereignisse sind kein Zustandswechsel.
    @MainActor
    @Test func aValidEventWithoutNewEvidenceChangesNoRunState() async throws {
        let (rig, file) = try await playingRig("herkunft-gueltig")
        defer { rig.stop(); try? FileManager.default.removeItem(at: file) }
        let relay = try #require(rig.engine.eventRelay)
        #expect(await rig.waitUntil(10) { (rig.engine.player?.time.intValue ?? 0) > 600 })
        let valid = Stamp(epoch: rig.engine.gate.activeEpoch, role: .active)
        let phase = rig.engine.gate.phase
        let used = rig.engine.gate.budget.used
        rig.engine.handleRelayEvent(.init(event: .trackUpdated, stamp: valid), from: relay)
        #expect(rig.engine.gate.phase == phase)
        #expect(rig.engine.gate.budget.used == used)
        #expect(rig.engine.state == .playing)
    }

    /// **Relais-Test, nachgeholt (D2-2 → D2-3):** Was beim Abbau noch im Strom des Relais steht, verändert
    /// keinen Engine-Zustand mehr — weder den sichtbaren Zustand noch den Stopp-Zähler noch die Entprellung.
    /// Die Ereignisse werden in einem Zug eingereiht und der Abbau folgt im selben Schritt: Der Empfang kam
    /// nie zum Zug, seine Aufgabe ist gekündigt.
    @MainActor
    @Test func pendingStreamElementsAfterTeardownChangeNothing() async throws {
        let (rig, file) = try await playingRig("relais-abbau")
        defer { rig.stop(); try? FileManager.default.removeItem(at: file) }
        let relay = try #require(rig.engine.eventRelay)
        let stamp = Stamp(epoch: rig.engine.gate.activeEpoch, role: .active)
        try? await Task.sleep(for: .milliseconds(300)) // Nachläufer des Starts abwarten
        let stoppedBefore = rig.engine.stoppedEventCount
        let loggedBefore = rig.engine.lastLoggedRawEvent
        let statesBefore = rig.log.states.count

        relay.mediaPlayerStateChanged(.stopping)
        relay.mediaPlayerStateChanged(.stopped)
        relay.mediaPlayerStateChanged(.error)
        relay.mediaPlayerStateChanged(.playing)
        relay.mediaPlayerBufferingChanged(0.3)
        rig.engine.teardown()
        try? await Task.sleep(for: .milliseconds(500))
        #expect(rig.engine.state == .idle)
        #expect(rig.engine.stoppedEventCount == stoppedBefore, "Ein Stromelement nach dem Abbau zählte als Stopp")
        #expect(rig.engine.lastLoggedRawEvent == nil || rig.engine.lastLoggedRawEvent == loggedBefore, "Die Entprellung wurde umgestellt")
        // Auch ein von Hand eingespeistes, **gültig gestempeltes** Element erreicht den abgebauten Engine-Zustand
        // nicht: Das Relais ist nicht mehr das aktive.
        for event in [VLC4SignalTranslator.Event.stopping, .stopped, .error, .playing, .paused] {
            rig.engine.handleRelayEvent(.init(event: event, stamp: stamp), from: relay)
        }
        #expect(rig.engine.state == .idle)
        #expect(rig.engine.stoppedEventCount == stoppedBefore)
        let after = rig.log.states.dropFirst(statesBefore)
        #expect(after.allSatisfy { $0 == .idle }, "Nach dem Abbau kam noch etwas: \(Array(after))")
    }

    /// V3.4: Die Frist der verlorenen Ereignisse gehört zu einer Epoche. Eine Antwort für einen ersetzten
    /// Lauf (alte Epoche) ändert nichts; die der aktuellen belegt das Öffnen.
    @MainActor
    @Test func missingEventRecoveryIsBoundToTheEpoch() async throws {
        let (rig, file) = try await playingRig("verloren")
        defer { rig.stop(); try? FileManager.default.removeItem(at: file) }
        let current = try #require(rig.engine.gate.current)
        let replaced = PlaybackRunGate.RunID(epoch: current.epoch - 1, generation: current.generation)
        rig.engine.run.sawOpeningOrPlaying = false
        rig.engine.run.startUptime = ProcessInfo.processInfo.systemUptime - 5
        let gateBefore = rig.engine.gate
        rig.engine.recoverMissingEvents(for: replaced)
        #expect(rig.engine.gate == gateBefore, "Eine Antwort für einen ersetzten Lauf änderte das Gate")
        #expect(rig.engine.run.sawOpeningOrPlaying == false)
        // Der aktuelle Lauf ist schon bestätigt: Die Synthese gilt nur in `opening` (Tabelle) und ergibt nichts.
        rig.engine.recoverMissingEvents(for: current)
        #expect(rig.engine.gate == gateBefore, "Die Synthese ist nur in `opening` erlaubt")
        #expect(rig.engine.state == .playing)
    }

    /// V3.3: Der Fortschrittsbeleg kommt auch aus dem Takt, nicht nur beim Eingang eines Ereignisses: Nach
    /// Sekunden ungestörter Wiedergabe, ohne weiteres Ereignis, steht der Lauf im Übersetzer als „mit
    /// Fortschritt" — ein `Stopping` wäre jetzt ein Lauf-Ende. (Geprüft an einer Kopie des Übersetzers; der
    /// echte bleibt unberührt.)
    @MainActor
    @Test func theTickReportsProgressEvidenceWithoutEvents() async throws {
        let (rig, file) = try await playingRig("takt-beleg")
        defer { rig.stop(); try? FileManager.default.removeItem(at: file) }
        #expect(await rig.waitUntil(10) { (rig.engine.player?.time.intValue ?? 0) > 1_500 })
        try? await Task.sleep(for: .seconds(1)) // mindestens ein Takt ohne Ereignis
        #expect(rig.engine.gate.phase == .confirmed, "Der Takt hat den Fortschritt nicht gemeldet")
    }

    /// V3.5: Ein echter Stillstand — die Verbindung bleibt offen, es kommen keine Daten mehr — wird an der
    /// Statistik erkannt (`readBytes` und `displayedPictures` stehen) und löst den Neuansatz aus: Der Server
    /// sieht eine weitere Anfrage, ohne dass der Test etwas abbricht.
    @MainActor
    @Test func aRealStallIsRecoveredFromTheStatistics() async throws {
        let file = try await ArchiveTestMovie.make(name: "stillstand", seconds: 40, networkOptimized: true)
        defer { try? FileManager.default.removeItem(at: file) }
        let body = try Data(contentsOf: file)
        let server = try await HeaderRecordingServer.start()
        defer { server.stop() }
        let path = "/b930/stillstand.mp4"
        var served = HeaderRecordingServer.ServedFile(body: body, truncatedTo: body.count * 15 / 100)
        served.holdsOpen = true
        server.serve(file: served, at: path)
        let rig = EngineRig()
        defer { rig.stop() }
        let url = try #require(URL(string: "http://127.0.0.1:\(server.port)\(path)"))

        rig.engine.load(MediaItem(id: "b930-stillstand", title: "Film", url: url, streamType: .ts, kind: .onDemand))
        rig.engine.play()
        #expect(await rig.waitUntil(30) { rig.engine.state == .playing }, "Kein Spielen: \(rig.log.states)")
        #expect(await rig.waitForVLCClockProgress(30) != nil, "Die VLC-Uhr stieg nie")
        let before = server.requests.filter { $0.path == path }.count
        #expect(await rig.waitUntil(45) { server.requests.filter { $0.path == path }.count > before },
                "Kein Neuansatz bei Stillstand: \(server.requests.count) Anfragen, Zustände \(rig.log.states)")
        #expect(!rig.log.states.contains(.ended), "Ein Stillstand ist kein Ende: \(rig.log.states)")
    }

    /// Ein echter VLC-Stopp erscheint im Zähler, auch wenn der Übersetzer ihn nur als Lauf-Ende
    /// meldet. Gezielt ausgelöst am Player, nicht erfunden.
    @MainActor
    @Test func aRealVLCStopIsCounted() async throws {
        let (rig, file) = try await playingRig("herkunft-stopp")
        defer { rig.stop(); try? FileManager.default.removeItem(at: file) }
        #expect(rig.engine.stoppedEventCount == 0, "Vor dem Stopp zählte schon etwas")
        rig.engine.player?.stop()
        #expect(await rig.waitUntil(10) { rig.engine.stoppedEventCount >= 1 },
                "Der VLC-Stopp erreichte den Zähler nicht. Zustände: \(rig.log.states)")
    }
}
