import AVFoundation
import Foundation
import Testing
import IPTVModels
@testable import IPTVPlayback

/// B-908 P5e: Unterscheidung zwischen programmatischem `seek(to:)` (Startsprung,
/// Angebotsannahme) und manuellem Spulen über die native AVKit-Transportleiste — gebunden an Medium und Auftrag,
/// inklusive Unterbrechung in beiden Ereignisreihenfolgen und spätem Abschluss nach Medienwechsel.
@MainActor
@Suite("AVKitPlaybackEngine – Externes Spulen (P5e)")
struct AVKitExternalSeekTests {
    private func loadedEngine(_ path: String = "a") -> (engine: AVKitPlaybackEngine, item: AVPlayerItem) {
        let engine = AVKitPlaybackEngine()
        let url = URL(string: "https://example.invalid/\(path).m3u8")!
        engine.load(MediaItem(id: path, title: "Film \(path)", url: url, streamType: .hls, kind: .onDemand))
        return (engine, engine.player.currentItem!)
    }

    @Test func regulaererStartsprungBeideReihenfolgenKeinExternesSpulenDanachManuellesSpulenSchon() {
        // Reihenfolge A: Zeitsprung während des Flugs (sperrt bis Bestätigung), danach Abschluss `finished: true`.
        let (engineA, itemA) = loadedEngine("a")
        var seeksA = 0
        engineA.onExternalUserSeek = { seeksA += 1 }
        let idA = engineA.beginProgrammaticSeek(for: itemA)
        #expect(engineA.hasUnverifiedTimeJump == false)
        engineA.handleTimeJumped(for: itemA, currentSeconds: 300.2)
        #expect(engineA.hasUnverifiedTimeJump == true, "ungeklärter Zeitsprung muss sofort sperren")
        engineA.completeProgrammaticSeek(id: idA, item: itemA, finished: true, landedSeconds: 300.2)
        #expect(engineA.hasUnverifiedTimeJump == false)
        #expect(seeksA == 0)
        // Danach echtes manuelles Spulen (auch zurück auf 300): zählt sofort.
        engineA.handleTimeJumped(for: itemA, currentSeconds: 300)
        #expect(seeksA == 1)
        engineA.teardown()

        // Reihenfolge B: Abschluss `finished: true` zuerst, danach einzelner Zeitsprung an Landeposition.
        let (engineB, itemB) = loadedEngine("b")
        var seeksB = 0
        engineB.onExternalUserSeek = { seeksB += 1 }
        let idB = engineB.beginProgrammaticSeek(for: itemB)
        engineB.completeProgrammaticSeek(id: idB, item: itemB, finished: true, landedSeconds: 301.0)
        #expect(engineB.hasUnverifiedTimeJump == false)
        engineB.handleTimeJumped(for: itemB, currentSeconds: 301.2)
        #expect(seeksB == 0)
        engineB.handleTimeJumped(for: itemB, currentSeconds: 1_200)
        #expect(seeksB == 1)
        engineB.teardown()
    }

    @Test func unterbrechungUndUnabhaengigeMeldungSperrenSofortUndMeldenExternesSpulen() {
        // Reihenfolge 1: Zeitsprung während des Flugs sperrt sofort, danach `finished: false` verwirft.
        let (engine1, item1) = loadedEngine("i1")
        var seeks1 = 0
        engine1.onExternalUserSeek = { seeks1 += 1 }
        let id1 = engine1.beginProgrammaticSeek(for: item1)
        engine1.handleTimeJumped(for: item1, currentSeconds: 1_200)
        #expect(engine1.hasUnverifiedTimeJump == true)
        #expect(seeks1 == 0)
        engine1.completeProgrammaticSeek(id: id1, item: item1, finished: false)
        #expect(engine1.hasUnverifiedTimeJump == false)
        #expect(seeks1 == 1, "Unterbrechung des Startsprungs muss externes Spulen melden")
        engine1.teardown()

        // Reihenfolge 2: `finished: false` zuerst, danach Zeitsprung.
        let (engine2, item2) = loadedEngine("i2")
        var seeks2 = 0
        engine2.onExternalUserSeek = { seeks2 += 1 }
        let id2 = engine2.beginProgrammaticSeek(for: item2)
        engine2.completeProgrammaticSeek(id: id2, item: item2, finished: false)
        #expect(seeks2 == 1)
        engine2.handleTimeJumped(for: item2, currentSeconds: 1_200)
        #expect(seeks2 == 2)
        engine2.teardown()

        // Reihenfolge 3: unabhängiger Zeitsprung an fremder Position vor regulärem Abschluss (`finished: true`).
        let (engine3, item3) = loadedEngine("i3")
        var seeks3 = 0
        engine3.onExternalUserSeek = { seeks3 += 1 }
        let id3 = engine3.beginProgrammaticSeek(for: item3)
        engine3.handleTimeJumped(for: item3, currentSeconds: 1_200)
        #expect(engine3.hasUnverifiedTimeJump == true)
        engine3.completeProgrammaticSeek(id: id3, item: item3, finished: true, landedSeconds: 300)
        #expect(engine3.hasUnverifiedTimeJump == false)
        #expect(seeks3 == 1, "Abweichung zwischen Zeitsprung und Landeposition muss externes Spulen melden")
        engine3.teardown()
    }

    @Test func spaeterAbschlussNachMedienwechselOderZweitemProgrammatischemSprungBleibtWirkungslos() {
        let (engine, item1) = loadedEngine("m1")
        var seeks = 0
        engine.onExternalUserSeek = { seeks += 1 }
        let id1 = engine.beginProgrammaticSeek(for: item1)

        // Zweiter programmatischer Sprung auf demselben Medium ersetzt id1: Abbruch von id1 darf nicht als Nutzer-Spulen gelten.
        let id2 = engine.beginProgrammaticSeek(for: item1)
        engine.completeProgrammaticSeek(id: id1, item: item1, finished: false)
        #expect(seeks == 0)
        engine.handleTimeJumped(for: item1, currentSeconds: 600)
        engine.completeProgrammaticSeek(id: id2, item: item1, finished: true, landedSeconds: 600)
        #expect(seeks == 0)

        // Medienwechsel während aktivem Sprung: verspäteter Abschluss des alten Items berührt das neue Medium nicht.
        let idOld = engine.beginProgrammaticSeek(for: item1)
        engine.load(MediaItem(
            id: "m2", title: "Film m2", url: URL(string: "https://example.invalid/m2.m3u8")!, streamType: .hls, kind: .onDemand
        ))
        let item2 = engine.player.currentItem!
        let idNew = engine.beginProgrammaticSeek(for: item2)
        engine.completeProgrammaticSeek(id: idOld, item: item1, finished: false)
        #expect(seeks == 0, "veralteter Abschluss nach Medienwechsel meldet nichts")
        engine.handleTimeJumped(for: item2, currentSeconds: 400)
        engine.completeProgrammaticSeek(id: idNew, item: item2, finished: true, landedSeconds: 400)
        #expect(seeks == 0)
        engine.teardown()
    }
}
