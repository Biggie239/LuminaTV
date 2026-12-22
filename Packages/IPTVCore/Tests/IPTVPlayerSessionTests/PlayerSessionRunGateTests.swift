import Foundation
import Testing
import IPTVModels
import IPTVPlayback
import IPTVSync
import SwiftData
@testable import IPTVPlayerSession

/// B-930 D2-3b (PR B): Die Sitzung mit einer Engine-Attrappe, die sich wie die gegatete VLC-Engine verhält.
@MainActor
@Suite("PlayerSessionModel – Lauf-Gate (D2-3b)")
struct PlayerSessionRunGateTests {
    /// Zählt die Aufrufe des Beobachters und hält den ersten an.
    @MainActor
    final class LookupScript {
        let signal = SessionTestSignal()
        private(set) var calls = 0
        func visit() async {
            calls += 1
            if calls == 1 { await signal.wait() }
        }
    }

    /// **G1:** A wartet auf die Fortsetzposition, B übernimmt und startet seinen Takt, erst dann antwortet A.
    /// B behält Takt und Position; A springt nicht und ersetzt den Takt nicht.
    @Test("G1: die späte Antwort eines ersetzten Versuchs ändert Takt und Position des neuen nicht")
    func aSupersededAttemptKeepsTheNewTickerAndPosition() async throws {
        let source = makeSessionSource()
        let streamID = "g1-ersetzter-versuch"
        let harness = try SessionHarness(
            item: sessionItem(streamID: streamID, kind: .vod, sourceID: source.id),
            source: source, resumePolicy: .automatic
        )
        try seedSessionSource(source, in: harness.container)
        try seedSessionProgress(streamID: streamID, sourceID: source.id, position: 42, duration: 100, in: harness.container)
        let script = LookupScript()
        harness.model.resumeLookupObserver = { await script.visit() }

        let runA = Task { @MainActor in await harness.model.resolveAndLoad(isAutoplayEnabled: false) }
        await sessionWaitUntil("Engine A") { harness.factory.engines.count == 1 && harness.model.engine != nil }
        let engineA = try #require(harness.factory.engines.first)
        engineA.emit(.playing)
        await sessionWaitUntil("A wartet auf die Position") { script.calls == 1 }

        let runB = Task { @MainActor in await harness.model.resolveAndLoad(isAutoplayEnabled: false) }
        await sessionWaitUntil("Engine B") { harness.factory.engines.count == 2 && harness.model.engine != nil }
        let engineB = try #require(harness.factory.engines.last)
        engineB.emit(.playing)
        await sessionWaitUntil("B springt und startet den Takt") {
            engineB.seekCalls == [42] && harness.model.progressTask != nil
        }
        let tickerB = try #require(harness.model.progressTask)

        await script.signal.open()
        await sessionDrain()
        #expect(engineA.seekCalls.isEmpty, "Der ersetzte Versuch sprang noch")
        #expect(engineB.seekCalls == [42])
        #expect(harness.model.progressTask == tickerB, "Der Takt von B wurde ersetzt")
        #expect(!tickerB.isCancelled, "Der Takt von B wurde beendet")

        engineB.finishStateStream()
        await runB.value
        await runA.value
    }

    /// **S-404:** Der Fehler eines Titels, den der Anbieter nicht bereitstellt, kommt ohne vorheriges `.playing`
    /// (die Engine veröffentlicht erst nach einem Beleg): Die Umleitung „früher Fehler" und die Meldung
    /// „Anbieter stellt Titel nicht bereit" greifen, der Fortschrittstakt startet nie.
    @Test("S-404: loading → failed ohne playing — Anbieter-Meldung und kein Fortschrittstakt")
    func earlyFailureWithoutPlayingKeepsTheRefusalMessage() async throws {
        let source = makeSessionSource()
        let harness = try SessionHarness(item: sessionItem(kind: .vod, sourceID: source.id), source: source)
        try seedSessionSource(source, in: harness.container)
        await harness.refusalProbe.setResult(.providerRefusesTitle)
        let run = Task { @MainActor in await harness.model.resolveAndLoad(isAutoplayEnabled: false) }
        await sessionWaitUntil("Engine") { harness.factory.engines.count == 1 && harness.model.engine != nil }
        let engine = try #require(harness.factory.engines.first)
        engine.emit(.loading)
        engine.emit(.failed(.loadFailed("provider")))
        await sessionWaitUntil("Anbieter-Meldung") { failureIsProviderRefusal(harness.model.phase) }
        #expect(harness.model.progressTask == nil, "Ein Titel ohne Bild startete einen Fortschrittstakt")
        #expect(harness.model.didPlaySinceLastLoad == false)
        #expect(harness.model.didBeginPlayback == false)
        #expect(engine.seekCalls.isEmpty)
        await run.value
    }

    // Die ungebundene Reaktivierung einer Serienfolge entfiel mit B-931: Jede Serienfolge ist gebunden und reaktiviert
    // nur über das Buch. Denselben Vertrag prüft `PlayerSessionBoundStartTests` T4, auch ohne Zugang.
}
