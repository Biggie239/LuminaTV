import Foundation
import Testing
import UIKit
import IPTVModels
import IPTVPlayback
import VLCKit
@testable import IPTVPlayer_iOS

/// B-930 D2-3b (PR B), Plan Abschnitt 9: Das Lauf-Gate mit der **echten Engine** und echtem VLC. Jeder Test
/// nennt die Fehlerwirkung, die er festhält — ein aufgegebener, beendeter, unbestätigter oder ersetzter Lauf
/// darf nichts mehr auslösen.
@Suite(.serialized) struct VLCRunGateHostedTests {
    typealias Stamp = VLC4SignalTranslator.Stamp

    private func isFailed(_ state: PlaybackState) -> Bool {
        if case .failed = state { true } else { false }
    }

    @MainActor
    private func playingRig(_ name: String, seconds: Int = 12) async throws -> (EngineRig, URL) {
        let file = try await ArchiveTestMovie.make(name: name, seconds: seconds)
        let rig = EngineRig()
        rig.engine.load(EngineRig.movie(file))
        rig.engine.play()
        #expect(await rig.waitUntil(20) { rig.engine.state == .playing }, "Kein .playing: \(rig.log.states)")
        try? await Task.sleep(for: .milliseconds(300)) // Nachläufer des Starts abwarten
        return (rig, file)
    }

    /// Schickt Rohereignisse mit gültigem Stempel durch den echten Eingang der Engine.
    @MainActor
    private func inject(_ events: [VLC4SignalTranslator.Event], into rig: EngineRig) throws {
        let relay = try #require(rig.engine.eventRelay)
        let stamp = Stamp(epoch: rig.engine.gate.activeEpoch, role: .active)
        for event in events { rig.engine.handleRelayEvent(.init(event: event, stamp: stamp), from: relay) }
    }

    // MARK: H-404

    /// **L2/L3:** Bei HTTP 404 kommt `Playing` rund 50 ms vor `Error`. Die Sitzung sieht `loading → failed`,
    /// nie `.playing` dazwischen.
    @MainActor
    @Test func h404NeverPublishesPlayingBeforeFailed() async throws {
        let server = try await HeaderRecordingServer.start()
        defer { server.stop() }
        let rig = EngineRig()
        defer { rig.stop() }
        let missing = try #require(URL(string: "http://127.0.0.1:\(server.port)/b930/gate-fehlt.mp4"))
        rig.engine.load(EngineRig.movie(missing))
        rig.engine.play()
        #expect(await rig.waitUntil(15) { isFailed(rig.engine.state) }, "Kein .failed: \(rig.log.states)")
        try? await Task.sleep(for: .seconds(1))
        #expect(!rig.log.states.contains(.playing), "Der unbestätigte Lauf zeigte .playing: \(rig.log.states)")
        #expect(rig.log.states.filter(isFailed).count == 1, "Der terminale Zustand wird genau einmal gemeldet (I4)")
    }

    /// **L2 deterministisch:** Roh-`Playing`, dann `Error` (wie bei 404, auch wenn der Simulator das `Playing` nicht
    /// immer liefert): Es wird nie `.playing` veröffentlicht.
    @MainActor
    @Test func h404RawPlayingThenErrorNeverPublishesPlaying() async throws {
        let server = try await HeaderRecordingServer.start()
        defer { server.stop() }
        let rig = EngineRig()
        defer { rig.stop() }
        let missing = try #require(URL(string: "http://127.0.0.1:\(server.port)/b930/gate-fehlt2.mp4"))
        rig.engine.load(EngineRig.movie(missing))
        rig.engine.play()
        try inject([.opening, .playing, .buffering(0.5), .buffering(1)], into: rig)
        try inject([.error], into: rig)
        #expect(await rig.waitUntil(5) { isFailed(rig.engine.state) }, "Kein .failed: \(rig.log.states)")
        try? await Task.sleep(for: .milliseconds(300))
        #expect(!rig.log.states.contains(.playing), "Der unbestätigte Lauf zeigte .playing: \(rig.log.states)")
    }

    // MARK: H-Aufgabe

    /// **L1:** Nach dem Aufgeben ändern späte Ereignisse, Takt und Frist nichts mehr.
    @MainActor
    @Test func h_GiveUpMakesLateEventsHarmless() async throws {
        let (rig, file) = try await playingRig("gate-aufgabe")
        defer { rig.stop(); try? FileManager.default.removeItem(at: file) }
        rig.engine.execute(rig.engine.gate.giveUp(), VLCOrderContext(failure: .providerSilent))
        #expect(isFailed(rig.engine.state))
        try? await Task.sleep(for: .milliseconds(300)) // Nachläufer des Stopps abwarten
        let statesBefore = rig.log.states.count
        let gateBefore = rig.engine.gate
        try inject([.playing, .buffering(0.4), .buffering(1), .paused, .opening, .error], into: rig)
        try? await Task.sleep(for: .seconds(1.5))
        #expect(rig.engine.gate.phase == gateBefore.phase)
        #expect(rig.log.states.count == statesBefore, "Nach der Aufgabe kam noch etwas: \(rig.log.states.dropFirst(statesBefore))")
        #expect(isFailed(rig.engine.state))
        #expect(rig.engine.runTickTask == nil, "Der Takt lebt nach der Aufgabe weiter")
    }

    // MARK: H-Ruhe

    /// **L12/L13:** Nach dem Ende ändern Takt, Sprung und Getter nichts.
    @MainActor
    @Test func hRuheAfterTheEndNothingChanges() async throws {
        let (rig, file) = try await playingRig("gate-ruhe", seconds: 3)
        defer { rig.stop(); try? FileManager.default.removeItem(at: file) }
        #expect(await rig.waitUntil(20) { rig.engine.state == .ended }, "Kein Ende: \(rig.log.states)")
        let oldRun = try #require(rig.engine.gate.current)
        let gateBefore = rig.engine.gate
        let statesBefore = rig.log.states.count
        rig.engine.runTick(for: oldRun)
        rig.engine.seek(to: 1)
        rig.engine.setPlaybackRate(.double)
        #expect(rig.engine.player?.rate == 1, "Das Tempo erreichte einen beendeten Lauf")
        for _ in 0..<100 { _ = rig.engine.playbackTime; _ = rig.engine.progressEvidenceTime }
        try? await Task.sleep(for: .seconds(1))
        #expect(rig.engine.gate == gateBefore, "Ein Lauf nach dem Ende änderte das Gate")
        #expect(rig.engine.seekTask == nil)
        #expect(rig.engine.pendingSeek == nil)
        #expect(rig.engine.wallClockBase == 0 && rig.engine.wallClockAnchor == nil, "Ein Sprung nach dem Ende schrieb die Ersatzuhr")
        #expect(rig.log.states.count == statesBefore, "Zustände: \(rig.log.states.dropFirst(statesBefore))")
    }

    // MARK: H-Pause2

    /// **L9:** Ein zweites Roh-`Playing` zwischen `pause()` und `Paused` veröffentlicht nie `.playing`.
    @MainActor
    @Test func hPause2TwoRawPlayingsBeforePaused() async throws {
        let (rig, file) = try await playingRig("gate-pause2", seconds: 20)
        defer { rig.stop(); try? FileManager.default.removeItem(at: file) }
        let before = rig.log.states.count
        rig.engine.pause()
        try inject([.playing, .playing], into: rig)
        #expect(await rig.waitUntil(10) { rig.engine.state == .paused }, "Kein .paused: \(rig.log.states)")
        #expect(!rig.log.states.dropFirst(before).contains(.playing), "Zustände: \(rig.log.states.dropFirst(before))")
        #expect(rig.engine.gate.pauseWished)
    }

    // MARK: H-PauseNeuansatz

    /// **Z1/L14:** Ein Neuansatz mit Pausenwunsch öffnet stumm und pausiert beim ersten `Playing` — ohne je
    /// `.playing` zu zeigen; das Tempo steht dann wieder.
    @MainActor
    @Test func hPauseRestartKeepsTheWishAndRestoresTheRate() async throws {
        let file = try await ArchiveTestMovie.make(name: "gate-pause-neu", seconds: 40, networkOptimized: true)
        defer { try? FileManager.default.removeItem(at: file) }
        let server = try await HeaderRecordingServer.start()
        defer { server.stop() }
        let path = "/b930/gate-pause-neu.mp4"
        server.serve(file: HeaderRecordingServer.ServedFile(body: try Data(contentsOf: file)), at: path)
        let rig = EngineRig()
        defer { rig.stop() }
        let url = try #require(URL(string: "http://127.0.0.1:\(server.port)\(path)"))
        rig.engine.load(MediaItem(id: "b930-pause-neu", title: "Film", url: url, streamType: .unknown, kind: .onDemand))
        rig.engine.play()
        #expect(await rig.waitUntil(30) { rig.engine.state == .playing }, "Kein Spielen: \(rig.log.states)")
        rig.engine.setPlaybackRate(.oneAndAHalf)
        rig.engine.pause()
        #expect(await rig.waitUntil(10) { rig.engine.state == .paused }, "Kein .paused: \(rig.log.states)")
        let before = rig.log.states.count
        let requests = server.requests.filter { $0.path == path }.count
        // Ein unaufgefordertes Ende des Laufs (Abriss) mit Pausenwunsch → Neuansatz.
        try inject([.stopping], into: rig)
        #expect(await rig.waitUntil(30) { server.requests.filter { $0.path == path }.count > requests },
                "Kein Neuansatz: \(rig.log.states)")
        #expect(await rig.waitUntil(30) { rig.engine.state == .paused && rig.engine.player?.rate == PlaybackRateChoice.oneAndAHalf.factor },
                "Tempo oder Pause nicht wiederhergestellt: \(rig.log.states.dropFirst(before)), Tempo \(String(describing: rig.engine.player?.rate))")
        #expect(!rig.log.states.dropFirst(before).contains(.playing), "Zustände: \(rig.log.states.dropFirst(before))")
    }

    // MARK: H-PauseSprung

    /// **L10:** Ein Sprung bei gehaltener Pause spielt nicht — das Gate sagt `mayCallPlay == false`.
    @MainActor
    @Test func hPauseSeekDoesNotPlay() async throws {
        let (rig, file) = try await playingRig("gate-pause-sprung", seconds: 20)
        defer { rig.stop(); try? FileManager.default.removeItem(at: file) }
        rig.engine.pause()
        #expect(await rig.waitUntil(10) { rig.engine.state == .paused })
        var probe = rig.engine.gate
        #expect(probe.requestSeek().mayCallPlay == false)
        let before = rig.log.states.count
        rig.engine.seek(to: 10)
        try? await Task.sleep(for: .seconds(2.5))
        #expect(rig.engine.state == .paused)
        #expect(!rig.log.states.dropFirst(before).contains(.playing), "Zustände: \(rig.log.states.dropFirst(before))")
    }

    // MARK: H-TS

    /// **U4/L8:** Ein Neuansatz bei TS (keine eigene Länge) springt über den Anteil; Anbieter-Sekunden erreichen
    /// weder Anzeige noch Fortschritt noch Ersatzuhr.
    @MainActor
    @Test func hTSFractionRestartShowsNoProviderSeconds() async throws {
        let (rig, file) = try await playingRig("gate-ts", seconds: 20)
        defer { rig.stop(); try? FileManager.default.removeItem(at: file) }
        let run = try #require(rig.engine.gate.current)
        // Das Abbild eines TS-Titels: keine eigene Länge, Soll-Laufzeit von der Gegenstelle.
        let snapshot = RestartPoint.Snapshot(
            confirmedSeconds: 8, confirmedFraction: 0.4, openSeek: nil, ownLength: nil, expectedDuration: 600
        )
        rig.engine.restartRun(cause: .stalled(.stalled), snapshot: snapshot, for: run)
        #expect(rig.engine.gate.current != run, "Der Neuansatz hat keinen neuen Lauf begonnen")
        #expect(rig.engine.pendingSeek == nil, "Anbieter-Sekunden stehen in der Anzeige")
        #expect(rig.engine.wallClockBase == 0, "Anbieter-Sekunden stehen in der Ersatzuhr")
        #expect(await rig.waitUntil(20) { rig.engine.seekTask != nil || rig.engine.gate.seek.stand != .pending },
                "Der Anteilssprung wurde nie ausgeführt")
        if let kind = rig.engine.seekTask?.kind, case .seconds = kind { Issue.record("Ein Sekundensprung bei TS") }
    }

    // MARK: H-StillstandPause

    /// **L11:** Zwischen `pause()` und `Paused` zählt die Stillstandswache nicht.
    @MainActor
    @Test func hStallJudgementIgnoresAHeldPause() async throws {
        let (rig, file) = try await playingRig("gate-still-pause", seconds: 20)
        defer { rig.stop(); try? FileManager.default.removeItem(at: file) }
        let run = try #require(rig.engine.gate.current)
        rig.engine.pause()
        // Über die Stillstandsschwelle hinaus (10 s): ohne die Frage ans Gate käme ein Neuansatz.
        for _ in 0..<13 {
            rig.engine.checkForStall(for: run)
            try? await Task.sleep(for: .seconds(1))
        }
        #expect(rig.engine.gate.current == run, "Ein Neuansatz zwischen pause() und Paused")
        #expect(rig.engine.gate.budget.used == 0)
    }

    // MARK: H-Getter

    /// **L13:** Hundert Lesungen ändern nichts — auch nicht einen abgelaufenen Sprung.
    @MainActor
    @Test func hGetterReadsAreSideEffectFree() async throws {
        let (rig, file) = try await playingRig("gate-getter", seconds: 20)
        defer { rig.stop(); try? FileManager.default.removeItem(at: file) }
        rig.engine.seek(to: 15)
        rig.engine.seekTask?.issuedAtUptime -= SeekLandingRule.landingDeadline + 5
        let gateBefore = rig.engine.gate
        let pendingBefore = rig.engine.pendingSeek
        let baseBefore = rig.engine.wallClockBase
        for _ in 0..<100 { _ = rig.engine.playbackTime; _ = rig.engine.progressEvidenceTime; _ = rig.engine.readVLCClock() }
        #expect(rig.engine.gate == gateBefore)
        #expect(rig.engine.pendingSeek == pendingBefore)
        #expect(rig.engine.wallClockBase == baseBefore)
    }

    // MARK: G7

    /// **G7:** Ein eingereihter Parser-Rücklauf nach Ende, Fehler und Replay ändert nur das Bildformat.
    @MainActor
    @Test func g7ParserCallbackOnlyChangesThePictureFormat() async throws {
        let (rig, file) = try await playingRig("gate-parser", seconds: 3)
        defer { rig.stop(); try? FileManager.default.removeItem(at: file) }
        let media = try #require(rig.engine.activeVLCMedia)
        #expect(await rig.waitUntil(20) { rig.engine.state == .ended })
        await expectOnlyGravityChanges(rig, media, "nach dem Ende")
        rig.engine.play() // Replay desselben Objekts
        #expect(await rig.waitUntil(20) { rig.engine.state == .playing }, "Kein .playing nach dem Replay: \(rig.log.states)")
        await expectOnlyGravityChanges(rig, media, "nach dem Replay")
        rig.engine.execute(rig.engine.gate.giveUp(), VLCOrderContext(failure: .providerSilent))
        await expectOnlyGravityChanges(rig, media, "nach dem Fehler")
    }

    @MainActor
    private func expectOnlyGravityChanges(_ rig: EngineRig, _ media: VLCMedia, _ phase: String) async {
        let current = rig.engine.gate.current
        let phaseBefore = rig.engine.gate.phase
        let stateBefore = rig.engine.state
        let applications = rig.engine.gravityApplications
        rig.engine.mediaDidFinishParsing(media)
        #expect(await rig.waitUntil(5) { rig.engine.gravityApplications > applications }, "Kein Bildformat \(phase)")
        #expect(rig.engine.gate.current == current && rig.engine.gate.phase == phaseBefore, "Der Parser-Rücklauf änderte den Lauf \(phase)")
        #expect(rig.engine.state == stateBefore, "Der Parser-Rücklauf änderte den Zustand \(phase)")
    }

    // MARK: Weg 5 und 8 (Archiv)

    private func archiveItem(_ url: URL) -> MediaItem {
        MediaItem(id: "b930-gate-archiv", title: "Archiv", url: url, streamType: .unknown, kind: .live, archiveSegmentDuration: 60)
    }

    /// **Weg 5:** Ein Sprung über die zugesagte Länge (VLC kennt noch keine) schreibt nach der Aufgabe weder Position
    /// noch Ersatzuhr noch Sprungstand.
    @MainActor
    @Test func w5ArchivePromiseSeekAfterGiveUpChangesNothing() async throws {
        let server = try await HeaderRecordingServer.start()
        defer { server.stop() }
        let file = try await ArchiveTestMovie.make(name: "gate-w5", seconds: 6, networkOptimized: true)
        defer { try? FileManager.default.removeItem(at: file) }
        var served = HeaderRecordingServer.ServedFile(body: try Data(contentsOf: file))
        served.responseDelay = 5
        server.serve(file: served, at: "/b930/w5.mp4")
        let rig = EngineRig()
        defer { rig.stop() }
        rig.engine.load(archiveItem(try #require(URL(string: "http://127.0.0.1:\(server.port)/b930/w5.mp4"))))
        try? await Task.sleep(for: .milliseconds(500))
        rig.engine.execute(rig.engine.gate.giveUp(), VLCOrderContext(failure: .providerSilent))
        let gateBefore = rig.engine.gate
        rig.engine.seek(to: 10)
        #expect(rig.engine.gate == gateBefore, "Ein Archivsprung nach der Aufgabe änderte das Gate")
        #expect(rig.engine.wallClockBase == 0, "Ein Archivsprung nach der Aufgabe schrieb die Ersatzuhr")
    }

    /// **Weg 8:** Der Anschluss auf derselben Instanz beginnt nur nach dem Ende des Mediums.
    @MainActor
    @Test func w8ContinueSeamlesslyIsRefusedWhileRunning() async throws {
        let file = try await ArchiveTestMovie.make(name: "gate-w8", seconds: 12)
        defer { try? FileManager.default.removeItem(at: file) }
        let rig = EngineRig()
        defer { rig.stop() }
        let item = archiveItem(file)
        rig.engine.load(item)
        rig.engine.play()
        #expect(await rig.waitUntil(20) { rig.engine.state == .playing })
        let run = rig.engine.gate.current
        #expect(rig.engine.continueSeamlessly(with: item) == false)
        #expect(rig.engine.gate.current == run, "Der Anschluss ersetzte einen laufenden Lauf")
    }
}
