import AVFoundation
import Foundation
import SwiftUI
import UIKit
import Testing
@testable import IPTVPlayer_iOS
import IPTVPlayback
import IPTVModels
import VLCKit

// MARK: - B-930 D2-4: Archiv unter VLCKit 4 — H6, H-M6, H-PauseStumm, Abriss

/// Eine echte Engine mit lokalem HTTP-Server und dem eingebetteten TS-Strom (`ArchiveTestStream`) — das Archivformat, an dem die
/// Grenze von 0,3 s aus U3 gemessen ist. Keine Anbieter, keine Zugangsdaten.
@MainActor
final class ArchiveTakeoverRig {
    struct Sample {
        let uptime: TimeInterval
        let displayed: Int
        let lost: Int
    }

    let server: HeaderRecordingServer
    let engine = VLCPlaybackEngine()
    let window: UIWindow
    var states: [PlaybackState] = []

    init() async throws {
        server = try await HeaderRecordingServer.start()
        let body = ArchiveTestStream.data
        for path in ["a", "b", "c"] { server.serve(file: .init(body: body), at: "/b930/\(path).ts") }
        window = UIWindow(frame: CGRect(x: 0, y: 0, width: 320, height: 240))
        let host = UIViewController()
        window.rootViewController = host
        window.makeKeyAndVisible()
        let canvas = UIView(frame: host.view.bounds)
        host.view.addSubview(canvas)
        engine.attach(drawable: canvas)
        engine.stateTap = { [weak self] in self?.states.append($0) }
    }

    func stop() {
        engine.stateTap = nil
        engine.teardown()
        server.stop()
    }

    func item(_ name: String) throws -> MediaItem {
        MediaItem(
            id: "b930-\(name)", title: "Archiv", url: try #require(URL(string: "http://127.0.0.1:\(server.port)/b930/\(name).ts")),
            streamType: .ts, kind: .live, archiveSegmentDuration: 60
        )
    }

    func waitUntil(_ seconds: Int, _ condition: () -> Bool) async -> Bool {
        let deadline = ContinuousClock.now + .seconds(seconds)
        while ContinuousClock.now < deadline {
            if condition() { return true }
            try? await Task.sleep(for: .milliseconds(20))
        }
        return condition()
    }

    /// Setzt die drei Zeichen der Übertragungsfreigabe (ihre Messung belegt `VLCArchiveTransferContractHostedTests`).
    func markTransferComplete() {
        engine.archiveStandby.transferCompleteGeneration = engine.archiveStandby.activeSignal.generation
    }

    /// A spielt mit Bild bis zum Ende; B wird so vorbereitet, dass es rund `holdSeconds` gehalten ist, wenn A endet.
    /// - Returns: die Länge von B in Sekunden. **Bezug ist die bekannte Dauer des Stroms** (`ArchiveTestStream.seconds`, positiv
    ///   und vorab geprüft, K9): VLC meldet für einen TS über HTTP vor dem Spielen keine Länge (0), die Dauer des Containers
    ///   (ffprobe 14,05 s) liegt also nicht an VLC, sondern am Strom.
    func playAThenPrepareB(holdSeconds: Double) async throws -> Double {
        engine.load(try item("a"))
        engine.play()
        #expect(await waitUntil(25) { engine.state == .playing && engine.hasDisplayedPictureOfCurrentMedia }, "A kommt nicht ins Bild: \(states)")
        let prepareAt = max(0.5, Double(ArchiveTestStream.seconds) - holdSeconds - 1.2)
        #expect(await waitUntil(40) { Double(engine.player?.time.intValue ?? 0) / 1_000 >= prepareAt }, "A erreicht \(prepareAt) s nicht")
        markTransferComplete()
        #expect(engine.prepareArchiveStandby(try item("b"), generation: 1), "B wird nicht vorbereitet")
        #expect(await waitUntil(25) { engine.archiveStandbyStatus == .ready(generation: 1) }, "B wird nicht bereit")
        let length = Double(ArchiveTestStream.seconds)
        #expect(length > 0 && !ArchiveTestStream.data.isEmpty, "B hat keine positive, bekannte Länge")
        #expect(await waitUntil(40) { engine.state == .ended }, "A endet nicht")
        return length
    }

    /// Zählerproben alle 20 ms bis `seconds` nach `origin`; prüft dabei: Bei offener Übernahmephase ist B nie hörbar und die
    /// Ersatzuhr nie verankert (Schritt und Rücksprung geben weder Ton noch Uhr frei, A3).
    func sampleCounters(from origin: TimeInterval, seconds: Double) async -> (samples: [Sample], audibleWhileHeld: Bool) {
        var samples: [Sample] = []
        var audibleWhileHeld = false
        while ProcessInfo.processInfo.systemUptime - origin < seconds {
            let now = ProcessInfo.processInfo.systemUptime
            let statistics = engine.currentStatistics()
            samples.append(Sample(uptime: now, displayed: statistics.displayedPictures, lost: statistics.lostPictures))
            if engine.gate.handoff != .none, engine.player?.audio?.isMuted == false || engine.wallClockAnchor != nil {
                audibleWhileHeld = true
            }
            try? await Task.sleep(for: .milliseconds(20))
        }
        return (samples, audibleWhileHeld)
    }

    /// Das letzte Sample bis `offset` Sekunden nach `origin`.
    static func value(_ samples: [Sample], at offset: Double, from origin: TimeInterval) -> Sample? {
        samples.last { $0.uptime - origin <= offset }
    }
}

@Suite(.serialized) struct VLCArchiveTakeoverHostedTests {
    /// **H6 (U3b, K9):** B 14 s, Halten 3 s und 12 s. Kein zu frühes Ende (≥ Länge − 0,3 s am TS, dem Archivformat), gemessen von
    /// `play()` bis zum ersten `Stopping` mit monotonen Zeitstempeln; das Bild läuft (+2 bis +6 s ≥ 60 gezeigte, ≤ 40 verlorene),
    /// genau ein `.playing`, kein `.paused`, genau ein Rücksprung (der Start-Rücksprung), B bei offener Phase nie hörbar.
    /// Der Anlaufverzug bis zum ersten Bild wird gemessen und ausgegeben.
    @MainActor
    @Test(arguments: [3.0, 12.0]) func dieUebernahmeSpringtAnDenAnfangUndHaeltEndeUndBild(holdSeconds: Double) async throws {
        let rig = try await ArchiveTakeoverRig()
        defer { rig.stop() }
        let length = try await rig.playAThenPrepareB(holdSeconds: holdSeconds)
        let readyAt = try #require(rig.engine.standbyReadyUptime)
        let statesBefore = rig.states.count

        let calledAt = ProcessInfo.processInfo.systemUptime
        #expect(rig.engine.takeOverArchiveStandby(generation: 1, mayStartAudio: { true }, declined: {}) == .taken)
        let playAt = try #require(rig.engine.takeoverPlayUptime)
        let held = calledAt - readyAt
        #expect(abs(held - holdSeconds) < 2.5, "tatsächliches Halten \(held) s statt \(holdSeconds) s")

        let measured = await rig.sampleCounters(from: playAt, seconds: 7)
        #expect(!measured.audibleWhileHeld, "B war bei offener Übernahmephase hörbar oder die Ersatzuhr verankert")
        #expect(await rig.waitUntil(30) { rig.engine.firstStopUptime != nil }, "B endet nicht: \(rig.states)")
        let stopAt = try #require(rig.engine.firstStopUptime)
        let ran = stopAt - playAt
        let firstPicture = measured.samples.first { $0.displayed > 0 }.map { $0.uptime - playAt }
        let anlauf = firstPicture.map { String($0) } ?? "nie"
        print("H6-MESSUNG halten=\(held) laenge=\(length) laufzeit=\(ran) abstand=\(length - ran) anlaufBild=\(anlauf)")
        #expect(firstPicture != nil && firstPicture! < 3, "Anlaufverzug bis zum ersten Bild: \(String(describing: firstPicture))")
        #expect(readyAt < playAt && playAt < stopAt, "Zeitstempel nicht monoton")
        #expect(ran >= length - 0.3, "B endet \(length - ran) s zu früh (Grenze 0,3 s)")

        let at2 = try #require(ArchiveTakeoverRig.value(measured.samples, at: 2, from: playAt))
        let at6 = try #require(ArchiveTakeoverRig.value(measured.samples, at: 6, from: playAt))
        #expect(at6.displayed - at2.displayed >= 60, "Bild läuft nicht: \(at6.displayed - at2.displayed) gezeigte in 4 s")
        #expect(at6.lost <= 40, "zu viele verlorene Bilder: \(at6.lost)")
        let afterTakeover = rig.states[statesBefore...]
        #expect(afterTakeover.filter { $0 == .playing }.count == 1, "genau ein .playing: \(Array(afterTakeover))")
        #expect(!afterTakeover.contains(.paused), "kein .paused: \(Array(afterTakeover))")
        #expect(rig.engine.takeoverRewindCount == 1, "genau der Start-Rücksprung, gezählt: \(rig.engine.takeoverRewindCount)")
        #expect((rig.engine.lastRewindUptime ?? .infinity) <= playAt, "Der Rücksprung kam nach `play()`")
    }

    /// **Abriss-Vertragstest (M7):** Reißt die Übertragung ab (RST oder FIN vor dem zugesagten Ende), kommt die Zeile „end of stream“
    /// genauso wie beim echten Ende — ohne `Error`. Die Zeile belegt nur „diese Verbindung liest nicht mehr“; über das Ende
    /// urteilt die Sitzung.
    @MainActor
    @Test(arguments: [true, false]) func beimAbrissKommtDieZeileGenauSo(resets: Bool) async throws {
        let rig = try await ArchiveTakeoverRig()
        defer { rig.stop() }
        let path = "/b930/abriss.ts"
        let body = ArchiveTestStream.data
        var file = HeaderRecordingServer.ServedFile(body: body, truncatedTo: body.count * 40 / 100)
        file.holdsOpen = true
        rig.server.serve(file: file, at: path)
        rig.engine.load(try rig.item("abriss"))
        rig.engine.play()
        let signal = rig.engine.archiveStandby.activeSignal
        let deadline = ContinuousClock.now + .seconds(25)
        // Erst wenn der Server eine bediente Teilantwort in derselben Buchung zum Schnitt registriert hat
        // UND VLC spielt, ist der Schnitt garantiert wirksam — unabhängig von weiteren Range-Anfragen.
        func hasServedHeldPartial() -> Bool {
            rig.server.heldConnectionInfos(at: path).contains {
                $0.rangeStart == 0 && $0.deliveredBytes == file.sentBytes
            }
        }
        while ContinuousClock.now < deadline, !hasServedHeldPartial() || rig.engine.state != .playing {
            try await Task.sleep(for: .milliseconds(50))
        }
        try #require(rig.engine.state == .playing && hasServedHeldPartial(),
                     "Kein spielender Teilstrom vor dem Abriss: \(rig.states), \(rig.server.heldConnectionInfos(at: path))")
        try #require(!signal.hasEndOfStreamForCurrentGeneration)
        let cut = rig.server.cutHeldConnections(at: path, abruptly: resets)
        try #require(cut > 0)
        func confirmed() -> Bool { resets ? rig.server.resetCount(at: path) > 0 : rig.server.finCount(at: path) > 0 }
        while ContinuousClock.now < deadline, !confirmed() || !signal.hasEndOfStreamForCurrentGeneration {
            try await Task.sleep(for: .milliseconds(50))
        }
        #expect(confirmed(), "Der Server hat den Abriss nicht bestätigt")
        #expect(signal.hasEndOfStreamForCurrentGeneration, "keine Zeile beim Abriss (\(resets ? "RST" : "FIN")): \(rig.server.requests.map(\.path))")
    }

    /// **H-PauseStumm (A7/A11):** Im Archiv hält die Pause stumm. Sprung in der Pause: kein Zuwachs der gespielten Tonpuffer;
    /// Play macht wieder hörbar.
    @MainActor
    @Test func imArchivHaeltDiePauseStumm() async throws {
        let rig = try await ArchiveTakeoverRig()
        defer { rig.stop() }
        rig.engine.load(try rig.item("a"))
        rig.engine.play()
        #expect(await rig.waitUntil(25) { rig.engine.state == .playing && rig.engine.hasDisplayedPictureOfCurrentMedia }, "A kommt nicht ins Bild")
        #expect(await rig.waitUntil(5) { rig.engine.currentStatistics().playedAudioBuffers > 5 }, "kein Ton gezählt")

        rig.engine.pause()
        #expect(await rig.waitUntil(5) { rig.engine.state == .paused }, "keine Pause: \(rig.states)")
        #expect(rig.engine.gate.audioHeld, "Pause im Archiv hält stumm (audioHeld)")
        #expect(await rig.waitUntil(3) { rig.engine.player?.audio?.isMuted == true }, "Die Pause hält nicht stumm")
        try? await Task.sleep(for: .milliseconds(600))
        let pausedBuffers = rig.engine.currentStatistics().playedAudioBuffers
        rig.engine.seek(to: 3)
        // Der Sprung in der Pause lässt VLC einige Puffer ausgeben (gemessen: rund 8, auch stumm gezählt). Hörbar darf davon
        // nichts sein: Die Stummschaltung gilt in **jeder** Probe, und nach dem Sprung kommt kein weiterer Zuwachs.
        var unmutedSamples = 0
        let seekedAt = ProcessInfo.processInfo.systemUptime
        var buffersAfterOneSecond: Int?
        while ProcessInfo.processInfo.systemUptime - seekedAt < 2.5 {
            if rig.engine.player?.audio?.isMuted == false { unmutedSamples += 1 }
            if buffersAfterOneSecond == nil, ProcessInfo.processInfo.systemUptime - seekedAt >= 1 {
                buffersAfterOneSecond = rig.engine.currentStatistics().playedAudioBuffers
            }
            try? await Task.sleep(for: .milliseconds(20))
        }
        #expect(unmutedSamples == 0, "B war während der Pause nach dem Sprung hörbar: \(unmutedSamples) Proben")
        let settled = try #require(buffersAfterOneSecond)
        #expect(rig.engine.currentStatistics().playedAudioBuffers == settled, "Ton läuft in der Pause weiter")
        #expect(settled - pausedBuffers <= 20, "unbegrenzter Zuwachs in der Pause: \(settled - pausedBuffers)")
        #expect(rig.engine.state == .paused)

        rig.engine.play()
        #expect(await rig.waitUntil(5) { rig.engine.state == .playing }, "kein Spielen nach Play: \(rig.states)")
        #expect(await rig.waitUntil(3) { rig.engine.player?.audio?.isMuted == false }, "Play macht nicht hörbar")
        #expect(await rig.waitUntil(5) { rig.engine.currentStatistics().playedAudioBuffers - pausedBuffers > 10 }, "kein Ton nach Play")
    }

    /// **H-M6 (Variante 1):** Gelungener Anschluss auf derselben Instanz mit sofortigem Bild. Die Laufzeit reicht über die
    /// Sitzungsfrist (10 s) hinaus, es gibt keinen unnötigen Neuabruf (dieselbe Instanz, ein Medienwechsel, eine Anfrage am
    /// Dateianfang), das Fenster schließt mit dem Bild und `.playing` bleibt.
    @MainActor
    @Test func derAnschlussTraegtUeberDieSitzungsfristHinaus() async throws {
        let rig = try await ArchiveTakeoverRig()
        defer { rig.stop() }
        rig.engine.load(try rig.item("a"))
        rig.engine.play()
        #expect(await rig.waitUntil(25) { rig.engine.state == .playing && rig.engine.hasDisplayedPictureOfCurrentMedia }, "A kommt nicht ins Bild")
        #expect(await rig.waitUntil(40) { rig.engine.state == .ended }, "A endet nicht")
        let player = rig.engine.player
        let generation = rig.engine.loadGeneration
        let statesBefore = rig.states.count

        #expect(rig.engine.continueSeamlessly(with: try rig.item("c")))
        let switchedAt = ProcessInfo.processInfo.systemUptime
        #expect(await rig.waitUntil(15) { rig.engine.seamlessSwitch == nil && rig.engine.state == .playing }, "Fenster schließt nicht: \(rig.states)")
        // Über die Sitzungsfrist (4 s + 6 s) hinaus: B läuft weiter, ohne dass etwas neu lädt.
        while ProcessInfo.processInfo.systemUptime - switchedAt < 11 { try? await Task.sleep(for: .milliseconds(100)) }
        #expect(rig.engine.player === player, "dieselbe Instanz")
        #expect(rig.engine.loadGeneration == generation + 1, "genau ein Medienwechsel, kein Neuabruf")
        let afterSwitch = rig.states[statesBefore...]
        #expect(!afterSwitch.contains { if case .failed = $0 { true } else { false } } && !afterSwitch.contains(.idle), "\(Array(afterSwitch))")
        #expect(rig.engine.state == .playing || rig.engine.state == .ended)
        let starts = rig.server.requests.filter { $0.path == "/b930/c.ts" && $0.startsAtByteZero }.count
        #expect(starts == 1, "unnötiger Neuabruf: \(starts) Anfragen am Dateianfang")
        #expect(rig.engine.archiveStandby.retiree == nil)
    }

    /// **H-M6 (Variante 2, Weg 23):** Das Bild des neuen Mediums setzt spät ein (2 s nach dem Ton). Der Ton bestätigt den Lauf,
    /// aber Fenster, Standbild und der Bildbeleg bleiben, bis das erste Bild des Laufs da ist; erst dann schließt `.releasePicture`,
    /// und die Engine stellt der Sitzung `.playing` ein zweites Mal zu (K8).
    @MainActor
    @Test func einSpaetesBildSchliesstDasFensterErstMitDemBild() async throws {
        let fileA = try await ArchiveTestMovie.make(name: "m6-a", seconds: 3)
        let fileB = try await ArchiveTestMovie.make(name: "m6-b", seconds: 13, videoStartsAt: 2)
        defer {
            try? FileManager.default.removeItem(at: fileA)
            try? FileManager.default.removeItem(at: fileB)
        }
        let rig = try await ArchiveTakeoverRig()
        defer { rig.stop() }
        let item: (URL) -> MediaItem = {
            MediaItem(id: "b930-m6", title: "Archiv", url: $0, streamType: .unknown, kind: .live, archiveSegmentDuration: 60)
        }
        rig.engine.load(item(fileA))
        rig.engine.play()
        #expect(await rig.waitUntil(15) { rig.engine.state == .playing && rig.engine.hasDisplayedPictureOfCurrentMedia }, "A kommt nicht ins Bild")
        #expect(await rig.waitUntil(20) { rig.engine.state == .ended }, "A endet nicht")
        let statesBefore = rig.states.count

        #expect(rig.engine.continueSeamlessly(with: item(fileB)))
        // Der Ton bestätigt den Lauf, bevor das erste Bild kommt: Das Fenster darf nicht schließen.
        #expect(await rig.waitUntil(10) { rig.engine.gate.phase == .confirmed }, "B bestätigt sich nicht")
        var closedBeforePicture = false
        var sawLatePicture = false
        let deadline = ContinuousClock.now + .seconds(15)
        while ContinuousClock.now < deadline, !sawLatePicture {
            if rig.engine.seamlessSwitch == nil, !rig.engine.gate.ownPictureShown { closedBeforePicture = true }
            if rig.engine.gate.ownPictureShown { sawLatePicture = true }
            try? await Task.sleep(for: .milliseconds(10))
        }
        #expect(sawLatePicture, "das späte Bild kommt nie")
        #expect(!closedBeforePicture, "Das Fenster schloss vor dem eigenen Bild")
        #expect(await rig.waitUntil(5) { rig.engine.seamlessSwitch == nil }, "Das Fenster schließt mit dem Bild nicht")
        #expect(rig.engine.hasDisplayedPictureOfCurrentMedia)
        let afterSwitch = Array(rig.states[statesBefore...])
        #expect(afterSwitch.last == .playing, "die Engine stellt die Bestätigung nach dem Bild zu: \(afterSwitch)")
    }

    /// **M10g, Nebenbefund:** Für ein frisch geladenes A läuft der Archiv-Takt von selbst. Ohne ihn blieb die Übertragungswache
    /// stumm, und B wurde nie vorbereitet. Hier kommen die drei Zeichen ohne Handgriff zusammen (echter HTTP-Strom).
    @MainActor
    @Test func fuerEinFrischGeladenesALaeuftDerArchivTakt() async throws {
        let rig = try await ArchiveTakeoverRig()
        defer { rig.stop() }
        rig.engine.load(try rig.item("a"))
        rig.engine.play()
        #expect(rig.engine.archiveWatchTask != nil, "Der Archiv-Takt läuft nicht für ein frisch geladenes A")
        #expect(await rig.waitUntil(30) { rig.engine.isArchiveTransferComplete },
                "Die Übertragung wird nie als fertig erkannt: \(rig.engine.archiveStandby.transferWatch)")
    }

    /// **K6:** Liest A nach der erkannten Freigabe erneut (der Lesezähler wächst), ist die Freigabe überholt: Sie gilt nicht mehr,
    /// und `prepareArchiveStandby` verwirft sie beim Öffnen.
    @MainActor
    @Test func eineUeberholteFreigabeWirdBeimOeffnenVerworfen() async throws {
        let rig = try await ArchiveTakeoverRig()
        defer { rig.stop() }
        rig.engine.load(try rig.item("a"))
        rig.engine.play()
        #expect(await rig.waitUntil(25) { rig.engine.state == .playing && rig.engine.hasDisplayedPictureOfCurrentMedia }, "A kommt nicht ins Bild")
        rig.markTransferComplete()
        let read = UInt32(truncatingIfNeeded: try #require(rig.engine.activeVLCMedia).statistics.readBytes)
        rig.engine.archiveStandby.transferCompleteReadBytes = read
        #expect(rig.engine.isArchiveTransferComplete, "Ausgangslage: Freigabe gilt")
        // A „liest erneut“: Der gemerkte Stand liegt hinter dem Zähler.
        rig.engine.archiveStandby.transferCompleteReadBytes = read &- 1
        #expect(!rig.engine.isArchiveTransferComplete, "überholte Freigabe gilt noch")
        #expect(!rig.engine.prepareArchiveStandby(try rig.item("b"), generation: 1))
        #expect(rig.engine.archiveStandby.transferCompleteGeneration == nil, "die überholte Freigabe wird beim Öffnen verworfen")
        #expect(rig.engine.archiveStandby.standby == nil && rig.engine.archiveStandbyStatus == .none)
    }

    /// **Weg 23 mit scharfem Gegenversuch (Übernahme):** B setzt sein Bild spät ein (2 s nach dem Ton). Der Ton bestätigt den
    /// Lauf, aber Fenster und Bildbeleg bleiben bis zum ersten eigenen Bild; erst `.releasePicture` schließt das Fenster.
    @MainActor
    @Test func beiEinerUebernahmeSchliessenFensterUndBelegErstMitDemBild() async throws {
        let fileA = try await ArchiveTestMovie.make(name: "w23-a", seconds: 5)
        let fileB = try await ArchiveTestMovie.make(name: "w23-b", seconds: 13, videoStartsAt: 2)
        defer {
            try? FileManager.default.removeItem(at: fileA)
            try? FileManager.default.removeItem(at: fileB)
        }
        let rig = try await ArchiveTakeoverRig()
        defer { rig.stop() }
        let item: (URL) -> MediaItem = {
            MediaItem(id: "b930-w23", title: "Archiv", url: $0, streamType: .unknown, kind: .live, archiveSegmentDuration: 60)
        }
        rig.engine.load(item(fileA))
        rig.engine.play()
        #expect(await rig.waitUntil(15) { rig.engine.state == .playing && rig.engine.hasDisplayedPictureOfCurrentMedia }, "A kommt nicht ins Bild")
        rig.markTransferComplete()
        #expect(rig.engine.prepareArchiveStandby(item(fileB), generation: 1), "B wird nicht vorbereitet")
        #expect(await rig.waitUntil(20) { rig.engine.archiveStandbyStatus == .ready(generation: 1) }, "B wird nicht bereit")
        #expect(await rig.waitUntil(20) { rig.engine.state == .ended }, "A endet nicht")

        #expect(rig.engine.takeOverArchiveStandby(generation: 1, mayStartAudio: { true }, declined: {}) == .taken)
        #expect(rig.engine.seamlessSwitch != nil)
        var confirmedWithoutPicture = false
        var windowClosedEarly = false
        let deadline = ContinuousClock.now + .seconds(15)
        while ContinuousClock.now < deadline, !rig.engine.gate.ownPictureShown {
            if rig.engine.gate.phase == .confirmed { confirmedWithoutPicture = true }
            if rig.engine.seamlessSwitch == nil { windowClosedEarly = true }
            try? await Task.sleep(for: .milliseconds(10))
        }
        #expect(rig.engine.gate.ownPictureShown, "das späte Bild kommt nie")
        #expect(confirmedWithoutPicture, "Die Ausgangslage fehlt: Der Ton bestätigte den Lauf nicht vor dem Bild")
        #expect(!windowClosedEarly, "Das Fenster schloss vor dem eigenen Bild")
        #expect(await rig.waitUntil(5) { rig.engine.seamlessSwitch == nil }, "Das Fenster schließt mit dem Bild nicht")
        #expect(rig.engine.hasDisplayedPictureOfCurrentMedia)
    }
}
