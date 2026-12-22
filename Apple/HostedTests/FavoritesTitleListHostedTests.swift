import Foundation
import SwiftData
import Testing
import IPTVModels
import IPTVSync
@testable import IPTVPlayer_iOS

#if DEBUG
/// B-908 P6-3b (Plan §30.d FH1–FH8, FH-N1, FH-E, FH-E2, am echten Auslöser des Tabs): der echte Favoriten-Tab im Host, mit
/// gesteuerter Tick-Quelle und der Prüfnaht `FavoritesProbe`. Jede Aussage hängt an Quittungen, Haltern und Zählern.
@MainActor
@Suite(.serialized) struct FavoritesTitleListHostedTests {
    private func ids(_ loaded: FavoritesProbe.Loaded?) -> [String] {
        (loaded?.cards ?? []).map { String($0.split(separator: "/").last ?? "") }
    }

    /// B-908 G2: Die Übernahme (`TitleFavoriteSettle`) prüft Abbruch, Sperr-Epoche und Schlüssel in fester Reihenfolge. Welche dieser drei
    /// Prüfungen zuerst greift, hängt davon ab, ob SwiftUI die Aufgabe schon wegen des neuen Ladeschlüssels abgebrochen hat; die Aussage
    /// der Tests ist „verworfen, nichts übernommen“, nicht der Grund.
    private func wasSuperseded(_ outcome: FavoritesLoadOutcome?) -> Bool {
        switch outcome {
        case .discarded(.cancelled), .discarded(.lock), .discarded(.replaced): true
        default: false
        }
    }

    /// FH1: Tor zu: der Basisleser (alle drei Zeilen, „zuletzt favorisiert zuerst“), kein Tick-Lauscher, kein Lauf der Titel-Liste.
    @Test func fh1TheGateClosedIsTheBasePathWithoutAListener() async throws {
        let bed = try await FavoritesBed(gateOpen: false)
        defer { bed.tearDown() }
        await bed.waitLoaded(1)
        #expect(ids(bed.loaded.last) == ["c", "a", "b"] && bed.loaded.last?.isGrouping == false)
        await bed.settle()
        #expect(bed.listenings == 0 && bed.loadStarts == 0, "kein Lauscher, kein Lauf der Titel-Liste")
    }

    /// FH2: Tor auf: eine Karte je Titel; Vertreter ist die Fassung mit dem frühesten Stern (b), die Reihenfolge folgt ihm.
    @Test func fh2TheGateOpenShowsOneCardPerTitle() async throws {
        let bed = try await FavoritesBed(gateOpen: true)
        defer { bed.tearDown() }
        await bed.waitLoaded(1)
        #expect(ids(bed.loaded.last) == ["c", "b"] && bed.loaded.last?.outcome == .adopted)
        #expect(bed.listenings == 1 && bed.loadStarts == 1)
    }

    /// FH3: Sperre A→B→A, während die Lesung wartet: verworfen (Sperrzähler in der Erfassung); ein Wertvergleich sähe A=A.
    @Test func fh3ALockRoundTripWhileTheReadWaitsIsDiscarded() async throws {
        let bed = try await FavoritesBed(gateOpen: true, pin: true)
        defer { bed.tearDown() }
        await bed.waitLoaded(1)
        bed.holdNextRead()
        bed.changeCatalog()
        await bed.waitUntilHeld()
        try await bed.lockRoundTrip()
        bed.releaseHeld()
        await bed.waitLoaded(2)
        #expect(wasSuperseded(bed.loaded[1].outcome) && bed.loaded[1].cards.isEmpty, "der Lauf ist ersetzt: nichts übernommen")
    }

    /// FH3b (Fehlerklasse „Auslöser = Erfassung“): Ein falscher PIN-Versuch hebt den Sperrzähler, ohne den
    /// Sperrstand zu ändern, während die Lesung wartet. Die Erfassung weicht ab, der Lauf wird verworfen — und der Ladeschlüssel
    /// trägt den Zähler (`TitleListTrigger.lockRevision`), also folgt ein neuer, übernommener Lauf. Rot: `lockRevision` aus
    /// `TitleListTrigger` entfernen (dann kommt keine dritte Quittung, und die Notbremse schlägt an).
    @Test func fh3bAWrongPINWhileTheReadWaitsDiscardsTheRunAndStartsANewOne() async throws {
        let bed = try await FavoritesBed(gateOpen: true, pin: true)
        defer { bed.tearDown() }
        await bed.waitLoaded(1)
        bed.holdNextRead()
        bed.changeCatalog()
        await bed.waitUntilHeld()
        try await bed.wrongPIN()
        bed.releaseHeld()
        await bed.waitLoaded(3)
        // Die Reihenfolge der beiden Quittungen hängt vom Neuzeichnen ab; die Aussage nicht.
        let outcomes = bed.loaded.dropFirst().map(\.outcome)
        #expect(outcomes.contains { wasSuperseded($0) }, "der gehaltene Lauf wurde verworfen")
        #expect(outcomes.contains(.adopted), "ein Nachfolger vom Ladeschlüssel wurde übernommen")
    }

    /// FH3c: Ohne Betriebsart (Tor zu) ändert ein falscher PIN-Versuch den Ladeschlüssel nicht: kein zusätzlicher Lauf.
    @Test func fh3cAWrongPINWithTheGateClosedStartsNoLoad() async throws {
        let bed = try await FavoritesBed(gateOpen: false, pin: true)
        defer { bed.tearDown() }
        await bed.waitLoaded(1)
        await bed.waitRedraw(afterLoad: 1)
        try await bed.wrongPIN()
        await bed.settle()
        #expect(bed.loaded.count == 1 && bed.loadStarts == 0, "der Schlüssel ist ohne Betriebsart `nil`, der Basisweg bleibt wie heute")
    }

    /// FH3d: Lässt ein Sperrwechsel die Daten nicht mehr zu, leert der Tab Liste, **gemerkte Lesung** und
    /// Zähler (der Zähler steigt, wie es `GroupedEntryListSurface.listGeneration` verlangt). Der neue Lauf wird verworfen,
    /// bevor er zuweist; die Quittung zeigt den Stand, den das Leeren hinterlassen hat.
    @Test func fh3dALockChangeClearsTheHeldReadingAndBumpsTheListGeneration() async throws {
        let bed = try await FavoritesBed(gateOpen: true, pin: true)
        defer { bed.tearDown() }
        await bed.waitLoaded(1)
        let adopted = try #require(bed.loaded.first)
        bed.holdNextRead()
        bed.parental.relock()
        await bed.waitUntilHeld()
        bed.changeCatalog()
        bed.releaseHeld()
        await bed.waitLoaded(3)
        let discarded = try #require(bed.loaded.first { wasSuperseded($0.outcome) })
        #expect(!discarded.hasHeldReading, "die gemerkte Lesung ist weg")
        // Mindestens ein Leeren: Der Folgelauf (Katalogwechsel) leert vor seiner Lesung noch einmal, wann genau, ist offen.
        #expect(discarded.listGeneration > adopted.listGeneration, "das Leeren hat den Zähler erhöht")
    }

    /// FH4' (= ÜV4): Ausblenden zwischen Lesung und Übernahme: Die Marke weicht ab, der **aktuelle** Lauf wird verworfen und läuft genau
    /// **einmal** neu (Ladezähler +1, kein Tick nötig); der Folgelauf liest die Ausblendung und übernimmt. Rot: `TitleFavoriteSettle`
    /// liefert bei abweichender Marke kein `.retry` (dann kommt keine dritte Quittung, und die Notbremse schlägt an).
    @Test func fh4HidingBetweenReadAndAdoptionDiscardsAndRetriesOnce() async throws {
        let bed = try await FavoritesBed(gateOpen: true)
        defer { bed.tearDown() }
        await bed.waitLoaded(1)
        bed.holdNextRead()
        bed.changeCatalog()
        await bed.waitUntilHeld()
        try bed.hide("Movies EN")
        bed.releaseHeld()
        await bed.waitLoaded(2)
        #expect(bed.loaded[1].outcome == .discarded(.retry) && bed.loaded[1].cards.isEmpty)
        await bed.waitLoaded(3)
        #expect(bed.loaded.last?.outcome == .adopted && ids(bed.loaded.last) == ["c", "a", "b"], "b ist ausgeblendet: eigene Karte, a allein ein Titel")
        #expect(bed.loadStarts == 3, "genau eine Wiederholung")
    }

    /// FH6: Ausblenden bei offenem Tab: Der Tick startet einen neuen Ladelauf (Zähler im Ladeschlüssel).
    @Test func fh6HidingWithTheTabOpenStartsANewLoad() async throws {
        let bed = try await FavoritesBed(gateOpen: true)
        defer { bed.tearDown() }
        await bed.waitLoaded(1)
        try bed.hide("Movies EN")
        bed.tick()
        await bed.waitLoaded(2)
        #expect(bed.loadStarts == 2 && ids(bed.loaded.last) == ["c", "a", "b"], "vorher [c, b]: Die ausgeblendete Fassung ist jetzt eine eigene Karte")
    }

    /// FH7: Nutzerschalter aus bei offenem Tab: ein neuer Ladelauf, den heutigen Weg.
    @Test func fh7TheUserSwitchOffStartsABaseLoad() async throws {
        let bed = try await FavoritesBed(gateOpen: true)
        defer { bed.tearDown() }
        await bed.waitLoaded(1)
        await bed.waitRedraw(afterLoad: 1) // erst wenn der Tab sich nach der Übernahme neu gezeichnet hat, zählt der Wecker allein
        TitleGroupingUserSetting.setEnabled(false)
        await bed.waitLoaded(2)
        #expect(bed.loaded.last?.isGrouping == false && ids(bed.loaded.last) == ["c", "a", "b"])
    }

    /// FH8: Tor zu→auf (Debug): ein neuer Ladelauf mit der Betriebsart von jetzt.
    @Test func fh8TheGateChangingStartsNewLoads() async throws {
        let bed = try await FavoritesBed(gateOpen: true)
        defer { bed.tearDown() }
        await bed.waitLoaded(1)
        await bed.waitRedraw(afterLoad: 1)
        TitleGroupingReadGate.setDebugOverride(false)
        await bed.waitLoaded(2)
        #expect(bed.loaded.last?.isGrouping == false)
        await bed.waitRedraw(afterLoad: 2)
        TitleGroupingReadGate.setDebugOverride(true)
        await bed.waitLoaded(3)
        #expect(bed.loaded.last?.isGrouping == true && ids(bed.loaded.last) == ["c", "b"])
    }

    /// FH-N1: Stempel nicht aktuell: genau ein Ladelauf; die Lesung ohne Marke wird übernommen (nicht verworfen, kein Basislauf).
    @Test func fhN1AReadingWithoutAMarkIsAdoptedByOneLoad() async throws {
        let bed = try await FavoritesBed(gateOpen: true)
        defer { bed.tearDown() }
        await bed.waitLoaded(1)
        try bed.makeStampStale()
        bed.changeCatalog()
        await bed.waitLoaded(2)
        await bed.settle()
        #expect(bed.loadStarts == 2 && bed.loaded.count == 2, "ein Lauf je Auslöser")
        #expect(bed.loaded.last?.outcome == .adopted && bed.baseReads == 0, "ohne Marke übernommen, ohne zweiten Lesevorgang")
        #expect(ids(bed.loaded.last) == ["c", "a", "b"], "ungebündelt")
    }

    /// FH-E: Die Marke lässt sich nicht lesen: ein zusätzlicher Basislauf, dessen Karten stehen, keine gebündelte Karte.
    @Test func fhEAnUnreadableMarkReadsTheBaseOnceAndAdoptsIt() async throws {
        let bed = try await FavoritesBed(gateOpen: true)
        defer { bed.tearDown() }
        await bed.waitLoaded(1) // erst eingreifen, wenn der erste Lauf quittiert ist (sonst hinge es am Zeitpunkt des Neuzeichnens)
        bed.failMarkReads()
        bed.changeCatalog()
        await bed.waitLoaded(2)
        #expect(bed.loaded.last?.outcome == .fallback && bed.baseReads == 1)
        #expect(ids(bed.loaded.last) == ["c", "a", "b"], "Basisergebnis, keine gebündelte Karte")
    }

    /// FH-E2: Sperre A→B→A, während der Basislauf des Rückfalls wartet: verworfen (die Prüfungen gelten nach dem zweiten `await`).
    @Test func fhE2ALockRoundTripWhileTheFallbackWaitsIsDiscarded() async throws {
        let bed = try await FavoritesBed(gateOpen: true, pin: true)
        defer { bed.tearDown() }
        await bed.waitLoaded(1)
        bed.failMarkReads()
        bed.holdNextFallback()
        bed.changeCatalog()
        await bed.waitUntilHeld()
        try await bed.lockRoundTrip()
        bed.releaseHeld()
        await bed.waitLoaded(2)
        #expect(wasSuperseded(bed.loaded[1].outcome) && bed.baseReads >= 1)
    }

    // MARK: Tipp (FH5)

    private func tapCard(_ bed: FavoritesBed, _ streamID: String, remembered: String = "a") async throws {
        bed.holdReader(result: bed.deck(remembered: remembered))
        await bed.waitLoaded(1)
        let shown = try #require(bed.loaded.last)
        shown.tap(try #require(shown.cards.first { $0.hasSuffix("/\(streamID)") }))
    }

    /// FH5: Tipp auf die gezeigte Karte (Fassung b); der Leser liefert die gemerkte Fassung a: Das Ziel ist a.
    @Test func fh5TheTapOpensTheRememberedVersion() async throws {
        let bed = try await FavoritesBed(gateOpen: true)
        defer { bed.tearDown() }
        try await tapCard(bed, "b")
        await bed.waitForReader()
        #expect(bed.loaded.last?.targets().movie == nil, "bis der Leser antwortet, ist kein Ziel gesetzt")
        bed.releaseReader()
        await bed.waitTapsEnded(1)
        #expect(bed.loaded.last?.targets().movie == "a")
    }

    /// FH5: Greift die Sperre, während der Leser wartet, ist kein Ziel gesetzt.
    @Test func fh5ALockWhileTheReaderWaitsSetsNoTarget() async throws {
        let bed = try await FavoritesBed(gateOpen: true, pin: true)
        defer { bed.tearDown() }
        try await tapCard(bed, "b")
        await bed.waitForReader()
        bed.parental.relock()
        bed.releaseReader()
        await bed.waitTapsEnded(1)
        #expect(bed.loaded.last?.targets() == FavoritesProbe.Targets(), "kein Ziel")
    }

    /// FH5: Lesefehler des Lesers: der Basisweg der angetippten Karte (Fassung b).
    @Test func fh5AReadFailureFallsBackToTheTappedCard() async throws {
        let bed = try await FavoritesBed(gateOpen: true)
        defer { bed.tearDown() }
        bed.holdReader(result: nil)
        await bed.waitLoaded(1)
        let shown = try #require(bed.loaded.last)
        shown.tap(try #require(shown.cards.first { $0.hasSuffix("/b") }))
        await bed.waitForReader()
        bed.releaseReader()
        await bed.waitTapsEnded(1)
        #expect(bed.loaded.last?.targets().movie == "b")
    }

    /// Tor zu: Der Tipp ist der heutige Weg ohne Leser.
    @Test func theTapWithTheGateClosedIsTheBasePathWithoutAReader() async throws {
        let bed = try await FavoritesBed(gateOpen: false)
        defer { bed.tearDown() }
        await bed.waitLoaded(1)
        let shown = try #require(bed.loaded.last)
        shown.tap(try #require(shown.cards.first { $0.hasSuffix("/a") }))
        #expect(shown.targets().movie == "a" && bed.readerCalls.isEmpty && bed.tapsEnded == 0)
    }

    /// `clear()` setzt Einträge und gemerkte Lesung zurück und erhöht den Zähler (reiner Wert, ohne Host).
    @Test func clearingResetsEntriesAndTheHeldReadingAndBumpsTheGeneration() {
        var list = FavoritesTitleList()
        list.entries = []
        list.held = FavoritesTitleList.Held(
            capture: TitleListCapture(mode: .current, lockRevision: 1, catalogEpoch: 1, catalogGeneration: 1), generation: nil, hiddenMark: nil
        )
        list.listGeneration = 4
        list.clear()
        #expect(list.entries == nil && list.held == nil && list.listGeneration == 5)
    }
}
#endif
