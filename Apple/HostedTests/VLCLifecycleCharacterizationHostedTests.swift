import Foundation
import Network
import os
import Testing
import UIKit
import IPTVModels
import IPTVPlayback
import VLCKit
@testable import IPTVPlayer_iOS

// MARK: - B-930 D1: Lebenslauf der Engine unter VLCKit 3.7.4 (H2, H3)

/// Wie ein Titel endet und was danach gilt — mit der echten Engine und kleinen, zur Laufzeit
/// erzeugten Filmen (`ArchiveTestMovie`). Keine VLC-Typen: Der Test kompiliert unverändert gegen
/// jede VLCKit-Fassung und zeigt dort, was sich am sichtbaren Verhalten ändert.
@Suite(.serialized) struct VLCLifecycleCharacterizationHostedTests {
    private func makeMovie(_ name: String, seconds: Int = 4) async throws -> URL {
        try await ArchiveTestMovie.make(name: name, seconds: seconds)
    }

    @MainActor private func endedCount(_ rig: EngineRig) -> Int {
        rig.log.states.filter { $0 == .ended }.count
    }

    /// B-986: Wer einen Zustand sieht, findet ihn im selben Schritt im Mitschnitt. Ohne `await` dazwischen, damit kein
    /// Beobachter nachziehen kann: Zählstände direkt nach einem Zustandswechsel stimmen sonst nur zufällig.
    @MainActor
    @Test func derMitschnittIstNieAelterAlsDerZustand() async throws {
        let file = try await makeMovie("h2-mitschnitt")
        defer { try? FileManager.default.removeItem(at: file) }
        let rig = EngineRig()
        defer { rig.stop() }
        #expect(rig.log.states == [.idle])
        rig.engine.load(EngineRig.movie(file))
        #expect(rig.engine.state == .loading)
        #expect(rig.log.states == [.idle, .loading])
    }

    @MainActor
    @Test func einTitelEndetGenauEinmalMitEnded() async throws {
        let file = try await makeMovie("h2-ende")
        defer { try? FileManager.default.removeItem(at: file) }
        let rig = EngineRig()
        defer { rig.stop() }
        let streamed = rig.recordStream()

        rig.engine.load(EngineRig.movie(file))
        rig.engine.play()
        #expect(await rig.waitUntil(40) { rig.engine.state == .ended }, "kein Ende: \(rig.log.states)")
        // Nachzügler (`.stopped`, `.buffering`) dürfen weder ein zweites Ende noch etwas danach erzeugen.
        try? await Task.sleep(for: .seconds(2))
        #expect(endedCount(rig) == 1, "Zustände: \(rig.log.states)")
        #expect(rig.log.states.last == .ended, "Nach dem Ende kam noch etwas: \(rig.log.states)")
        #expect(await rig.waitUntil(5) { streamed.states == rig.log.states },
                "Strom \(streamed.states), veröffentlicht \(rig.log.states)")
    }

    @MainActor
    @Test func nachDemEndeIstRuheBisPlay() async throws {
        let file = try await makeMovie("h2-ruhe")
        defer { try? FileManager.default.removeItem(at: file) }
        let rig = EngineRig()
        defer { rig.stop() }

        rig.engine.load(EngineRig.movie(file))
        rig.engine.play()
        #expect(await rig.waitUntil(40) { rig.engine.state == .ended })
        let countAtEnd = rig.log.states.count
        try? await Task.sleep(for: .seconds(3))
        #expect(rig.log.states.count == countAtEnd, "Ohne `play()` bewegt sich nichts mehr: \(rig.log.states)")
        #expect(rig.engine.state == .ended)
    }

    @MainActor
    @Test func playNachDemEndeSpieltVonVorn() async throws {
        let file = try await makeMovie("h2-replay")
        defer { try? FileManager.default.removeItem(at: file) }
        let rig = EngineRig()
        defer { rig.stop() }

        rig.engine.load(EngineRig.movie(file))
        rig.engine.play()
        #expect(await rig.waitUntil(40) { rig.engine.state == .ended })

        rig.engine.play()
        // `.ended` wird verlassen; der Replay beginnt vorn und endet ein zweites Mal.
        #expect(await rig.waitUntil(15) { rig.engine.state == .playing }, "Kein Replay: \(rig.log.states)")
        // Die Stelle zeigt kurz noch den Wert vom Ende; sie muss binnen Sekunden vorn ankommen.
        #expect(await rig.waitUntil(5) { (rig.engine.playbackTime?.position ?? 99) < 2.5 },
                "Replay beginnt nicht vorn: \(String(describing: rig.engine.playbackTime))")
        #expect(await rig.waitUntil(40) { endedCount(rig) == 2 }, "Der Replay endete nicht: \(rig.log.states)")
    }

    @MainActor
    @Test func ladenEinesAnderenTitelsMeldetKeinEnded() async throws {
        let first = try await makeMovie("h2-erster", seconds: 12)
        let second = try await makeMovie("h2-zweiter", seconds: 12)
        defer {
            try? FileManager.default.removeItem(at: first)
            try? FileManager.default.removeItem(at: second)
        }
        let rig = EngineRig()
        defer { rig.stop() }

        rig.engine.load(EngineRig.movie(first, id: "b930-eins"))
        rig.engine.play()
        #expect(await rig.waitUntil(20) { rig.engine.state == .playing })
        rig.engine.load(EngineRig.movie(second, id: "b930-zwei"))
        rig.engine.play()
        #expect(await rig.waitUntil(20) { rig.engine.state == .playing })
        // Das Stoppen des ersten Titels ist kein Ende — auch nicht als Nachzügler.
        try? await Task.sleep(for: .seconds(3))
        #expect(endedCount(rig) == 0, "Titelwechsel meldete ein Ende: \(rig.log.states)")
    }

    /// Unter VLCKit 4 (D2-3): Ein fehlender Titel (404 über HTTP) meldet `.failed`, und der Übersetzer macht
    /// aus `Error` den Fehler und schluckt das folgende `Stopping`/`Stopped` — daraus wird nie ein Ende.
    ///
    /// **Beobachtet (kein Fehler des Übersetzers): VLC meldet bei 404 vor dem Fehler noch ein `Playing`** —
    /// gemessen im Geräteprotokoll (`opening`, `buffering(0.0)`, `playing` im Abstand von einer Millisekunde,
    /// `Error` und `Stopping` erst rund 50 ms später). Es ist ein echtes VLC-Ereignis, kein synthetisiertes;
    /// die Zustandsfolge ist deshalb `loading, playing, failed`. Die Engine veröffentlicht den Zustand, den
    /// VLC meldet, und erfindet keine Verzögerung. (Unter 3.7.4 blieb der Titel in `.loading`/`.buffering`,
    /// und die Sitzung brach über ihre Startfrist ab — eine im PR benannte Änderung.)
    @MainActor
    @Test func einFehlenderTitelMeldetFailedUndNieEnded() async throws {
        let server = try await HeaderRecordingServer.start()
        defer { server.stop() }
        let rig = EngineRig()
        defer { rig.stop() }
        let streamed = rig.recordStream()
        let missing = try #require(URL(string: "http://127.0.0.1:\(server.port)/b930/fehlt.mp4"))

        rig.engine.load(EngineRig.movie(missing))
        rig.engine.play()
        #expect(await rig.waitUntil(15) { if case .failed = rig.engine.state { true } else { false } },
                "Kein .failed: \(rig.log.states)")
        try? await Task.sleep(for: .seconds(2))
        #expect(server.requests.contains { $0.path == "/b930/fehlt.mp4" }, "VLC hat den Titel nie angefragt")
        #expect(endedCount(rig) == 0, "Zustände: \(rig.log.states)")
        // `.failed` ist das Letzte, was gemeldet wird: Das `Stopping`/`Stopped` danach ändert nichts.
        #expect(rig.log.states.last.map { if case .failed = $0 { true } else { false } } == true, "Zustände: \(rig.log.states)")
        // Nach `.failed` startet nichts mehr von selbst und auch nicht auf `play()` (V2.4): kein zweites Öffnen.
        let requestsAtFailure = server.requests.filter { $0.path == "/b930/fehlt.mp4" }.count
        let statesAtFailure = rig.log.states.count
        rig.engine.play()
        try? await Task.sleep(for: .seconds(2))
        #expect(server.requests.filter { $0.path == "/b930/fehlt.mp4" }.count == requestsAtFailure, "play() nach .failed öffnete neu")
        #expect(rig.log.states.count == statesAtFailure, "play() nach .failed änderte den Zustand: \(rig.log.states)")
        // Auch der Fehler kommt über den Strom bei der Sitzung an.
        #expect(await rig.waitUntil(5) { streamed.states == rig.log.states },
                "Strom \(streamed.states), veröffentlicht \(rig.log.states)")
    }

    // MARK: H3: Abriss und Laufzeit über HTTP

    /// **Ein Abriss mitten im Titel ist kein Ende** (B-930 V1, A1; unter 3.7.4 lehnte das Fehl-Ende-Gate ihn
    /// ab). Unter 4.x ist ein unaufgefordertes `Stopping` nur das Ende des *Laufs*; `decideRunEnd` urteilt:
    /// Die eigene Länge von VLC (40 s, Metadaten am Dateianfang) ist die Soll-Laufzeit, der Lauf endet bei
    /// rund 6 s — weit vor `Soll − 30 s` —, also folgt ein **Neuansatz** an derselben Stelle statt `.ended`.
    ///
    /// **Der Abriss kommt erst nach belegtem Wiedergabefortschritt**: Der Server liefert 15 %
    /// der Datei und hält die Verbindung offen; erst wenn die Engine `.playing` meldet und die aus VLC selbst
    /// gelesene Zeit steigt, bricht er sie ab (Reset oder FIN). Ein Titel, der nie Daten bekam oder nie
    /// spielte, besteht diesen Test nicht. Der Server verweigert danach jede weitere Verbindung — der
    /// Neuansatz scheitert also, bleibt aber nachweisbar (neue Anfrage) und endet nie in `.ended`.
    @MainActor
    @Test(arguments: [true, false])
    func einAbrissNachBelegtemFortschrittIstKeinEnde(abruptly: Bool) async throws {
        let file = try await ArchiveTestMovie.make(name: "h3-abriss", seconds: 40, networkOptimized: true)
        defer { try? FileManager.default.removeItem(at: file) }
        let body = try Data(contentsOf: file)
        let server = try await HeaderRecordingServer.start()
        defer { server.stop() }
        let path = "/b930/abriss-\(abruptly ? "rst" : "fin").mp4"
        var served = HeaderRecordingServer.ServedFile(body: body, truncatedTo: body.count * 15 / 100)
        served.holdsOpen = true
        server.serve(file: served, at: path)
        let rig = EngineRig()
        defer { rig.stop() }
        let url = try #require(URL(string: "http://127.0.0.1:\(server.port)\(path)"))

        rig.engine.load(MediaItem(id: "b930-abriss", title: "Film", url: url, streamType: .ts, kind: .onDemand))
        rig.engine.play()
        // Belegter Fortschritt: spielt UND die aus VLC selbst gelesene Zeit steigt (nicht die Ersatzuhr).
        #expect(await rig.waitUntil(30) { rig.engine.state == .playing }, "Kein Spielen vor dem Abriss: \(rig.log.states)")
        let progress = await rig.waitForVLCClockProgress(30)
        #expect(progress != nil, """
            Vorbedingung nicht erfüllt: Die aus VLC gelesene Zeit stieg nicht (Ersatzuhr zeigt \
            \(String(describing: rig.engine.playbackTime)), VLC-Probe \(String(describing: rig.engine.readVLCClock())))
            """)
        guard progress != nil else { return }
        let delivered = server.deliveredBytes(at: path)
        #expect(delivered > 0 && delivered < body.count, "Ausgeliefert: \(delivered) von \(body.count) Bytes")
        let requestsBeforeCut = server.requests.filter { $0.path == path }.count

        let cut = server.cutHeldConnections(at: path, abruptly: abruptly)
        #expect(cut >= 1, "Keine erfolgreich bediente Verbindung zum Abbrechen")
        // Der Abbruch zählt erst, wenn er bestätigt ist — und zwar auf dem jeweils eigenen Weg.
        #expect(await rig.waitUntil(5) {
            abruptly ? server.resetCount(at: path) >= 1 : server.finCount(at: path) >= 1
        }, "Abbruch nicht bestätigt: Resets \(server.resetCount(at: path)), FIN \(server.finCount(at: path))")
        #expect(abruptly ? server.finCount(at: path) == 0 : server.resetCount(at: path) == 0, "Beide Varianten nutzten denselben Schließweg")

        // Der Neuansatz ist nachweisbar: VLC fragt den Titel ein weiteres Mal an. Er endet nie als Titelende.
        #expect(await rig.waitUntil(25) { server.requests.filter { $0.path == path }.count > requestsBeforeCut },
                "Kein Neuansatz nach dem Abriss: Zustände \(rig.log.states)")
        try? await Task.sleep(for: .seconds(3))
        #expect(!rig.log.states.contains(.ended), "Abriss meldete ein Ende: \(rig.log.states)")
    }

    /// Der Server unterscheidet Reset und geordnetes Schließen am Draht — geprüft mit
    /// einem eigenen Client (ohne VLC): FIN kommt als Ende des Datenstroms ohne Fehler, der Reset als
    /// Fehler „Connection reset by peer".
    @MainActor
    @Test(arguments: [true, false])
    func resetUndFinSindAmDrahtUnterscheidbar(abruptly: Bool) async throws {
        let server = try await HeaderRecordingServer.start()
        defer { server.stop() }
        let path = "/b930/draht-\(abruptly ? "rst" : "fin").mp4"
        var served = HeaderRecordingServer.ServedFile(body: Data(repeating: 7, count: 4_000), truncatedTo: 1_000)
        served.holdsOpen = true
        server.serve(file: served, at: path)
        let port = try #require(NWEndpoint.Port(rawValue: server.port))
        let client = NWConnection(host: "127.0.0.1", port: port, using: .tcp)
        defer { client.cancel() }
        client.start(queue: DispatchQueue(label: "de.lokalwerk.iptv.b930-draht-client"))
        client.send(content: Data("GET \(path) HTTP/1.1\r\nHost: x\r\n\r\n".utf8), completion: .idempotent)

        let received = OSAllocatedUnfairLock<Int>(initialState: 0)
        let outcome = OSAllocatedUnfairLock<String?>(initialState: nil)
        @Sendable func readOn() {
            client.receive(minimumIncompleteLength: 1, maximumLength: 65_536) { data, _, isComplete, error in
                if let data { received.withLock { $0 += data.count } }
                if let error { outcome.withLock { $0 = "Fehler: \(error)" }; return }
                if isComplete { outcome.withLock { $0 = "Ende ohne Fehler" }; return }
                readOn()
            }
        }
        readOn()
        let rig = EngineRig()
        defer { rig.stop() }
        #expect(await rig.waitUntil(5) { received.withLock { $0 } >= 1_000 && server.deliveredBytes(at: path) >= 1_000 },
                "Teilantwort kam nicht an: \(received.withLock { $0 })")
        server.cutHeldConnections(at: path, abruptly: abruptly)
        #expect(await rig.waitUntil(5) { outcome.withLock { $0 } != nil }, "Client sah keinen Abschluss")
        let result = outcome.withLock { $0 } ?? "nichts"
        if abruptly {
            #expect(result.contains("54") || result.contains("ECONNRESET") || result.lowercased().contains("reset"), "Erwartet Reset, Client sah: \(result)")
        } else {
            #expect(result == "Ende ohne Fehler", "Erwartet geordnetes Ende, Client sah: \(result)")
        }
    }

    /// Ein vollständig ausgelieferter Titel über HTTP endet mit `.ended` — nicht mit einem Neuansatz: Die
    /// eigene Länge von VLC ist die Soll-Laufzeit, der Lauf endet bei ihr (V1.3).
    @MainActor
    @Test func einVollstaendigerTitelUeberHTTPEndetMitEnded() async throws {
        let file = try await ArchiveTestMovie.make(name: "h3-voll", seconds: 6, networkOptimized: true)
        defer { try? FileManager.default.removeItem(at: file) }
        let server = try await HeaderRecordingServer.start()
        defer { server.stop() }
        let path = "/b930/voll.mp4"
        server.serve(file: .init(body: try Data(contentsOf: file)), at: path)
        let rig = EngineRig()
        defer { rig.stop() }
        let url = try #require(URL(string: "http://127.0.0.1:\(server.port)\(path)"))

        rig.engine.load(MediaItem(id: "b930-voll", title: "Film", url: url, streamType: .ts, kind: .onDemand))
        rig.engine.play()
        #expect(await rig.waitUntil(40) { rig.engine.state == .ended }, "Kein Ende: \(rig.log.states)")
        // Kein Neuansatz auf dem Weg zum Ende: Der Zähler der Neuansätze steht auf 0. (Die Zahl der Anfragen
        // allein trennt das nicht — ein Neuansatz mit anschließendem Ende sähe am Ende gleich aus.)
        #expect(rig.engine.gate.budget.used == 0, "Ein vollständiger Titel wurde neu angesetzt")
        let requestsAtEnd = server.requests.filter { $0.path == path }.count
        try? await Task.sleep(for: .seconds(3))
        #expect(endedCount(rig) == 1 && rig.log.states.last == .ended, "Zustände: \(rig.log.states)")
        #expect(!rig.log.states.contains { if case .failed = $0 { true } else { false } }, "Zustände: \(rig.log.states)")
        #expect(server.requests.filter { $0.path == path }.count == requestsAtEnd, "Ein vollständiger Titel wird nicht neu angesetzt: \(server.requests)")
    }

    @MainActor
    @Test func mp4UeberHTTPHatEineLaufzeit() async throws {
        let seconds = 12
        let file = try await ArchiveTestMovie.make(name: "h3-laufzeit", seconds: seconds, networkOptimized: true)
        defer { try? FileManager.default.removeItem(at: file) }
        let server = try await HeaderRecordingServer.start()
        defer { server.stop() }
        server.serve(file: .init(body: try Data(contentsOf: file)), at: "/b930/laufzeit.mp4")
        let rig = EngineRig()
        defer { rig.stop() }
        let url = try #require(URL(string: "http://127.0.0.1:\(server.port)/b930/laufzeit.mp4"))

        rig.engine.load(MediaItem(id: "b930-laufzeit", title: "Film", url: url, streamType: .ts, kind: .onDemand))
        rig.engine.play()
        #expect(await rig.waitUntil(30) { rig.engine.state == .playing }, "Kein Spielen: \(rig.log.states)")
        #expect(await rig.waitUntil(10) { rig.engine.playbackTime?.duration != nil },
                "Keine Laufzeit: \(String(describing: rig.engine.playbackTime))")
        let duration = try #require(rig.engine.playbackTime?.duration)
        #expect(abs(duration - Double(seconds)) < 1.0, "Laufzeit \(duration) s statt \(seconds) s")
    }
}
