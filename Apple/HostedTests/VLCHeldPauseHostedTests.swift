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

/// B-899: Eine Pause beim Laden hält außerhalb des Archivs bis zum ausdrücklichen `play()` — mit
/// dem echten VLC und einer lokalen Datei. Nie `.playing`, VLC bestätigt die Pause und bleibt stumm.
@Suite(.serialized) struct VLCHeldPauseOutsideArchiveHostedTests {
    @MainActor
    private func waitUntil(_ seconds: Int, _ condition: () -> Bool) async -> Bool {
        let deadline = ContinuousClock.now + .seconds(seconds)
        while ContinuousClock.now < deadline {
            if condition() { return true }
            try? await Task.sleep(for: .milliseconds(50))
        }
        return condition()
    }

    @MainActor
    @Test func aPauseWhileLoadingHoldsSilentlyUntilPlay() async throws {
        let file = try await ArchiveTestMovie.make(name: "gehalten", seconds: 12)
        defer { try? FileManager.default.removeItem(at: file) }
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 320, height: 240))
        let host = UIViewController()
        window.rootViewController = host
        window.makeKeyAndVisible()
        let canvas = UIView(frame: host.view.bounds)
        host.view.addSubview(canvas)
        let engine = VLCPlaybackEngine()
        defer { engine.teardown() }
        engine.attach(drawable: canvas)

        engine.load(MediaItem(id: "b899-datei", title: "Film", url: file, streamType: .unknown, kind: .onDemand))
        engine.play()
        engine.pause()
        #expect(engine.pauseWished)
        #expect(engine.player?.audio?.isMuted == true)

        var everPlayed = false
        var everUnmuted = false
        let deadline = ContinuousClock.now + .seconds(2)
        while ContinuousClock.now < deadline {
            if engine.state == .playing { everPlayed = true }
            if engine.player?.audio?.isMuted != true { everUnmuted = true }
            try? await Task.sleep(for: .milliseconds(50))
        }
        #expect(!everPlayed, "Die gehaltene Pause lässt die Wiedergabe durch")
        // VLC zählt zur Ausgabe gereichte Puffer auch bei aktiver Stummschaltung.
        #expect(!everUnmuted, "VLC wurde vor dem ausdrücklichen play() entstummt")
        #expect(engine.state == .paused)
        #expect(engine.player?.isPlaying == false)
        #expect(engine.player?.audio?.isMuted == true)

        engine.play()
        #expect(!engine.pauseWished)
        #expect(await waitUntil(10) { engine.state == .playing }, "Kein .playing nach play()")
        #expect(engine.player?.audio?.isMuted == false)
    }
}
/// H5 (B-930 D1): Eine Pause beim Laden hält — und stoppt nichts und öffnet
/// nichts neu. Gemessen an dem, was die Oberfläche zeigt (Zustandsstrom, Ladenummer) und an der
/// Server-Grenze: Ein Stopp mit erneutem Öffnen, oder ein erneutes Setzen des Mediums, beginnt am
/// Dateianfang NEU (Anfrage ohne `Range` bzw. ab Byte 0). Spulen und Nachladen fragen dagegen ab
/// einem späteren Byte — diese Bereichsanfragen sind erlaubt. Ohne VLC-Typen.
extension VLCHeldPauseOutsideArchiveHostedTests {
    /// B-930 V2 (Z1, M1): Ein `pause()` direkt nach `play()` — vor dem ersten `Playing` — stoppt den 4.x-Player
    /// nicht und macht aus dem Stopp kein falsches Ende. Der Wunsch hält, das erste `Playing` löst genau ein
    /// `pause()` aus, und `play()` setzt fort.
    @MainActor
    @Test func aPauseRightAfterPlayDoesNotStopAndResumesOnPlay() async throws {
        let file = try await ArchiveTestMovie.make(name: "pause-sofort", seconds: 12)
        defer { try? FileManager.default.removeItem(at: file) }
        let rig = EngineRig()
        defer { rig.stop() }

        rig.engine.load(EngineRig.movie(file))
        rig.engine.play()
        rig.engine.pause()
        #expect(await rig.waitUntil(20) { rig.engine.state == .paused }, "Kein .paused: \(rig.log.states)")
        try? await Task.sleep(for: .seconds(2))
        #expect(rig.engine.state == .paused)
        #expect(rig.engine.stoppedEventCount == 0, "Die frühe Pause stoppte den Player (\(rig.engine.stoppedEventCount) Rohereignisse)")
        #expect(!rig.log.states.contains(.playing), "Während der gehaltenen Pause erschien Wiedergabe: \(rig.log.states)")
        #expect(!rig.log.states.contains(.ended), "Zustände: \(rig.log.states)")

        rig.engine.play()
        #expect(await rig.waitUntil(15) { rig.engine.state == .playing }, "Kein .playing nach play(): \(rig.log.states)")
        #expect(rig.engine.stoppedEventCount == 0)
        #expect(!rig.log.states.contains(.ended))
    }

    /// V2.4: `giveUpAfterStall` ruft `stop()` statt `pause()`, der eigene Stopp wird kein Ende, und danach
    /// startet nichts mehr — auch `play()` nicht.
    @MainActor
    @Test func givingUpStopsInsteadOfPausingAndRefusesPlay() async throws {
        let file = try await ArchiveTestMovie.make(name: "aufgeben", seconds: 12)
        defer { try? FileManager.default.removeItem(at: file) }
        let rig = EngineRig()
        defer { rig.stop() }

        rig.engine.load(EngineRig.movie(file))
        rig.engine.play()
        #expect(await rig.waitUntil(20) { rig.engine.state == .playing }, "Kein .playing: \(rig.log.states)")
        rig.engine.execute(rig.engine.gate.giveUp(), VLCOrderContext(failure: .providerSilent))
        guard case .failed = rig.engine.state else {
            Issue.record("Nach dem Aufgeben fehlt .failed: \(rig.engine.state)")
            return
        }
        #expect(await rig.waitUntil(10) { rig.engine.stoppedEventCount >= 1 }, "VLC wurde nicht gestoppt")
        try? await Task.sleep(for: .seconds(1))
        rig.engine.play()
        try? await Task.sleep(for: .seconds(2))
        guard case .failed = rig.engine.state else {
            Issue.record("play() nach dem Aufgeben änderte den Zustand: \(rig.engine.state)")
            return
        }
        #expect(!rig.log.states.contains(.ended), "Der eigene Stopp wurde als Ende gemeldet: \(rig.log.states)")
        #expect(rig.log.states.last.map { if case .failed = $0 { true } else { false } } == true, "Zustände: \(rig.log.states)")
    }

    /// V3.6 (Verdrahtung): Ein Sprung, der ohne Beleg bleibt, endet nach der Frist (`.timedOut`), statt ewig
    /// das Ziel zu zeigen; innerhalb der Frist bleibt er anhängig.
    @MainActor
    @Test func aSeekWithoutProofEndsAfterTheDeadline() async throws {
        let file = try await ArchiveTestMovie.make(name: "sprung-frist", seconds: 12)
        defer { try? FileManager.default.removeItem(at: file) }
        let rig = EngineRig()
        defer { rig.stop() }
        rig.engine.load(EngineRig.movie(file))
        rig.engine.play()
        #expect(await rig.waitUntil(20) { rig.engine.state == .playing })

        // Erst nach einer brauchbaren Uhrprobe greift die Fortschrittssperre für offene Sprünge.
        try #require(await rig.waitUntil(10) { rig.engine.run.clock.everUsable }, "Keine brauchbare Uhrprobe")

        let runID = try #require(rig.engine.gate.current)
        // Absichtlich jenseits der Dateilänge: VLC darf am relativen Fallback nicht abbrechen.
        rig.engine.seek(to: 500)
        #expect(rig.engine.gate.seek.stand == .pending)
        rig.engine.resolveSeek(for: runID)
        #expect(rig.engine.gate.seek.stand == .pending, "Innerhalb der Frist bleibt der Sprung anhängig")
        #expect(rig.engine.pendingSeek != nil)
        #expect(rig.engine.progressEvidenceTime == nil, "Ein offener Sprung liefert keinen Fortschrittsbeleg")
        rig.engine.seekTask?.issuedAtUptime -= SeekLandingRule.landingDeadline + 1
        rig.engine.resolveSeek(for: runID)
        #expect(rig.engine.gate.seek.stand == .unconfirmed, "Nach der Frist ohne Beleg endet der Sprung unbestätigt")
        #expect(rig.engine.pendingSeek == nil)
        #expect(rig.engine.progressEvidenceTime == nil, "Ein unbestätigter Sprung liefert keinen Fortschrittsbeleg")
    }

    /// V2.6: Ein Sprung im pausierten Zustand bleibt pausiert — kein `play()`, kein `.playing`, bis
    /// ausdrücklich `play()` kommt (M2: kein `Playing` bei Seek in `Paused`).
    @MainActor
    @Test func aSeekWhilePausedStaysPaused() async throws {
        let file = try await ArchiveTestMovie.make(name: "sprung-pause", seconds: 20)
        defer { try? FileManager.default.removeItem(at: file) }
        let rig = EngineRig()
        defer { rig.stop() }
        rig.engine.load(EngineRig.movie(file))
        rig.engine.play()
        #expect(await rig.waitUntil(20) { rig.engine.state == .playing })
        #expect(await rig.waitUntil(10) { (rig.engine.playbackTime?.position ?? 0) > 0.5 })
        rig.engine.pause()
        #expect(await rig.waitUntil(10) { rig.engine.state == .paused }, "Kein .paused: \(rig.log.states)")

        let statesBeforeSeek = rig.log.states.count
        rig.engine.seek(to: 10)
        try? await Task.sleep(for: .seconds(3))
        #expect(rig.engine.state == .paused, "Der Sprung setzte die Wiedergabe fort: \(rig.log.states)")
        #expect(!rig.log.states.dropFirst(statesBeforeSeek).contains(.playing), "Zustände nach dem Sprung: \(rig.log.states)")
        rig.engine.play()
        #expect(await rig.waitUntil(15) { rig.engine.state == .playing }, "Kein .playing nach play(): \(rig.log.states)")
    }

    /// Ein echter Sprung landet: Die Frist läuft nicht ab, die Stelle folgt dem Ziel.
    @MainActor
    @Test func aRealSeekLands() async throws {
        let file = try await ArchiveTestMovie.make(name: "sprung-echt", seconds: 20)
        defer { try? FileManager.default.removeItem(at: file) }
        let rig = EngineRig()
        defer { rig.stop() }
        rig.engine.load(EngineRig.movie(file))
        rig.engine.play()
        #expect(await rig.waitUntil(20) { rig.engine.state == .playing })
        #expect(await rig.waitUntil(10) { (rig.engine.playbackTime?.position ?? 0) > 0.5 })

        rig.engine.seek(to: 12)
        #expect(rig.engine.pendingSeek != nil)
        #expect(await rig.waitUntil(15) { rig.engine.gate.seek.stand == .landed }, "Der Sprung landete nie: \(rig.log.states)")
        #expect((rig.engine.playbackTime?.position ?? 0) >= 11, "Stelle nach der Landung: \(String(describing: rig.engine.playbackTime))")
        #expect(!rig.log.states.contains(.ended), "Zustände: \(rig.log.states)")
    }

    @MainActor
    @Test func aPauseWhileLoadingNeitherStopsNorReopens() async throws {
        let file = try await ArchiveTestMovie.make(name: "gehalten-server", seconds: 12)
        defer { try? FileManager.default.removeItem(at: file) }
        let server = try await HeaderRecordingServer.start()
        defer { server.stop() }
        let path = "/b930/gehalten.mp4"
        // Die Antwort kommt erst nach 2 s: Die Engine bleibt im Laden, wenn die Pause eintrifft.
        var served = HeaderRecordingServer.ServedFile(body: try Data(contentsOf: file))
        served.responseDelay = 2
        server.serve(file: served, at: path)
        let rig = EngineRig()
        defer { rig.stop() }
        let url = try #require(URL(string: "http://127.0.0.1:\(server.port)\(path)"))
        func fromStart() -> Int { server.requests.filter { $0.path == path && $0.startsAtByteZero }.count }
        func isIdle(_ state: PlaybackState) -> Bool { if case .idle = state { true } else { false } }

        rig.engine.load(MediaItem(id: "b930-h5", title: "Film", url: url, streamType: .unknown, kind: .onDemand))
        let generation = rig.engine.loadGeneration
        rig.engine.play()
        // Erst pausieren, wenn VLC das Medium wirklich geöffnet hat (erste Anfrage am Server): Eine
        // Pause im allerersten Augenblick ließe einen Stopp samt Neuöffnen unbemerkt verschmelzen.
        #expect(await rig.waitUntil(10) { !server.requests.filter { $0.path == path }.isEmpty }, "VLC hat nichts angefragt")
        rig.engine.pause()
        #expect(rig.engine.pauseWished)

        // Gehalten: kein Spielen, kein Ende, kein Fehler, nur das eine Anfangs-`.idle` — auch nicht
        // während eines Sprungs.
        try? await Task.sleep(for: .seconds(2))
        rig.engine.seek(to: 2)
        try? await Task.sleep(for: .seconds(2))
        #expect(rig.log.states.filter(isIdle).count == 1, "Zustände während der gehaltenen Pause: \(rig.log.states)")
        let unexpected = rig.log.states.filter { state in
            if case .playing = state { return true }
            if case .ended = state { return true }
            if case .failed = state { return true }
            return false
        }
        #expect(unexpected.isEmpty, "Zustände während der gehaltenen Pause: \(rig.log.states)")
        #expect(rig.engine.loadGeneration == generation, "Die Engine hat neu geladen")
        #expect(!server.requests.filter { $0.path == path }.isEmpty, "VLC hat den Titel nie angefragt")
        // Beobachtet (3 von 3 Läufen, VLCKit 3.7.4): VLC öffnet beim Laden zweimal vom Anfang
        // (Erkennen, dann Abspielen). Jede weitere Anfrage ab Byte 0 wäre ein Neustart.
        let openedAtLoad = fromStart()
        #expect(openedAtLoad == 2, "Öffnungen vom Dateianfang: \(openedAtLoad), Anfragen \(server.requests)")
        // Der Stopp selbst, an der Rohereignis-Grenze der Engine: Er erzeugt keinen sichtbaren Zustand
        // und muss nicht einmal eine Anfrage verändern — aber VLC meldet ihn.
        #expect(rig.engine.stoppedEventCount == 0, "VLC wurde in der Haltephase gestoppt (\(rig.engine.stoppedEventCount) Rohereignisse)")

        rig.engine.play()
        #expect(await rig.waitUntil(15) { rig.engine.state == .playing }, "Kein .playing nach play(): \(rig.log.states)")
        #expect(rig.engine.loadGeneration == generation)
        // Kein Stopp mit anschließendem Öffnen: Es kam keine weitere Anfrage vom Dateianfang an.
        #expect(fromStart() == openedAtLoad, "Neu geöffnet: Anfragen \(server.requests)")
        #expect(rig.engine.stoppedEventCount == 0, "VLC wurde gestoppt (\(rig.engine.stoppedEventCount) Rohereignisse)")
        #expect(rig.log.states.filter(isIdle).count == 1)
        #expect(!rig.log.states.contains(.ended))
        #expect(!rig.log.states.contains { if case .failed = $0 { true } else { false } })
    }
}

// MARK: - HR3 (B-930 D2-3b Neuentwurf K2): das Befehlsbuch mit dem echten VLC

extension VLCHeldPauseOutsideArchiveHostedTests {
    /// Pause und Play im selben Hauptaktor-Schritt: VLC beantwortet die überholte Pause später mit `Paused`. Diese späte
    /// Antwort wird nicht veröffentlicht (genau ein automatisches Play); ein **späteres** Anhalten, auch nach weiterem
    /// Zuwachs und einem zweiten Play, ist ein eigenes und wird als `.paused` gemeldet — kein weiteres Play.
    @MainActor
    @Test func aLatePauseAnswerIsCorrectedOnceAndALaterPauseIsPublished() async throws {
        let file = try await ArchiveTestMovie.make(name: "hr3", seconds: 12)
        defer { try? FileManager.default.removeItem(at: file) }
        let rig = EngineRig()
        defer { rig.stop() }
        rig.engine.load(EngineRig.movie(file))
        rig.engine.play()
        #expect(await rig.waitUntil(20) { rig.engine.state == .playing && rig.engine.hasDisplayedPictureOfCurrentMedia }, "Kein Bild")

        // Kein Ereignis dazwischen: beide Befehle gehen im selben Schritt raus.
        let before = rig.log.states.count
        rig.engine.pause()
        rig.engine.play()
        try? await Task.sleep(for: .seconds(1.5))
        let afterFirst = Array(rig.log.states.dropFirst(before))
        #expect(!afterFirst.contains(.paused), "Die späte Antwort wurde veröffentlicht: \(afterFirst)")
        #expect(rig.engine.player?.isPlaying == true, "B steht nach dem überholten Pausenbefehl")
        #expect(!rig.engine.gate.hasOpenPauseCommand)

        // Zuwachs, noch ein Play, dann hält VLC von selbst an: `.paused`, und es kommt kein automatisches Play mehr.
        let pictures = rig.engine.activeVLCMedia?.statistics.displayedPictures ?? 0
        #expect(await rig.waitUntil(5) { (rig.engine.activeVLCMedia?.statistics.displayedPictures ?? 0) > pictures })
        rig.engine.play()
        rig.engine.player?.pause()
        #expect(await rig.waitUntil(5) { rig.engine.state == .paused }, "Das spätere Anhalten wurde nicht veröffentlicht")
        try? await Task.sleep(for: .seconds(1))
        #expect(rig.engine.state == .paused)
        #expect(rig.engine.player?.isPlaying == false, "Es ging ein automatisches Play raus")
    }
}
