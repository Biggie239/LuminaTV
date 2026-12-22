import SwiftData
import Testing
import UIKit
import IPTVMetadata
import IPTVModels
import IPTVSync
@testable import IPTVPlayer_iOS

#if DEBUG
/// B-908 P6-2 (Plan §30.d SH1–SH7b, SH-R): die echte Suchseite (`SearchContent`) im Host, mit gesteuerter Tick-Quelle und
/// der Prüfnaht `SearchProbe`. Jede Aussage hängt an Quittungen, Haltern und Zählern, nie an Fristen.
@MainActor
@Suite(.serialized) struct SearchTitleListHostedTests {
    private func streamIDs(_ shown: SearchProbe.Shown) -> [String] {
        shown.cards.map { String($0.split(separator: "|").last ?? "") }.sorted()
    }

    private func isGrouping(_ mode: TitleListMode??) -> Bool { (mode ?? nil)?.isGrouping == true }

    /// SH1: Tor zu: Der Sucher bekommt `nil`, beide Fassungen sind Karten, und der Tipp ist der heutige Weg.
    @Test func sh1TheGateClosedIsTheBasePath() async throws {
        let bed = try await SearchBed(gateOpen: false)
        defer { bed.tearDown() }
        try await bed.type("Moon")
        await bed.waitShown(1)
        #expect(bed.searched.count == 1 && bed.searched[0] == nil, "titleMode == nil, nicht ein Modus mit isGrouping == false")
        let shown = try #require(bed.shown.last)
        #expect(streamIDs(shown) == ["a", "b"])
        shown.tap(shown.cards.first { $0.hasSuffix("|a") } ?? "")
        #expect(shown.targets().movie == "a", "der Tipp öffnet die angetippte Fassung ohne Leser")
    }

    /// SH2: Tor auf: zwei Fassungen, eine Karte; der Sucher bekommt die Betriebsart.
    @Test func sh2TheGateOpenShowsOneCardPerTitle() async throws {
        let bed = try await SearchBed(gateOpen: true)
        defer { bed.tearDown() }
        try await bed.type("Moon")
        await bed.waitShown(1)
        #expect(bed.searched.count == 1 && isGrouping(bed.searched.first))
        #expect(streamIDs(try #require(bed.shown.last)) == ["a"])
    }

    /// SH-R: Ruhezustand: Ohne Änderung ergibt die Eingabe genau einen Lauf, und sein Ergebnis wird übernommen. „Keine
    /// weitere Aufgabe“ ist das Ereignis `keyStarts` nach einer Ruhephase mit erzwungenem Neuzeichnen, nicht ein Takt.
    @Test func shRQuietStateRunsExactlyOnceAndAdoptsTheResult() async throws {
        let bed = try await SearchBed(gateOpen: true)
        defer { bed.tearDown() }
        try await bed.type("Moon")
        await bed.waitShown(1)
        await bed.renderPass()
        let starts = bed.keyStarts
        #expect(starts == bed.keyStartsAtShown[0], "nach der Zuweisung startet die Schlüsselaufgabe nicht noch einmal (kein zweiter Lauf)")
        #expect(bed.searched.count == 1 && bed.shown.count == 1)
        #expect(bed.shown.first?.hitsGeneration == 1)
        try await bed.expectKeyTaskSensorAlive(after: starts)
    }

    /// SH3: Sperrwechsel A→B→A, während der Nachlauf wartet: Das Ergebnis wird verworfen (Sperrzähler in der
    /// Erfassung). Ein Wertvergleich des Sperrstandes sähe A=A. Gemessen am **Tick-Lauf** (der Schlüsselwechsel
    /// bricht den Eingabelauf ab). Der Lauf hat die Zeile „Quiet Orbit 2“ noch nicht gesehen, die danach eingefügt wird:
    /// Jede Zuweisung nach dem Halt muss sie enthalten.
    @Test func sh3ALockRoundTripWhileTheRunWaitsIsDiscarded() async throws {
        let bed = try await SearchBed(gateOpen: true, pin: true)
        defer { bed.tearDown() }
        try await bed.type("Orbit")
        await bed.waitShown(1)
        let epochA = bed.parental.lockEpoch
        bed.holdNextRun()
        bed.tick()
        await bed.waitUntilHeld()
        let before = bed.shown.count
        bed.parental.relock()
        let pin = try #require(ParentalPIN("1234"))
        _ = await bed.parental.verify(pin)
        try #require(bed.parental.lockEpoch == epochA, "Voraussetzung: der Sperrstand ist wieder A")
        try await bed.insertOrbit()
        bed.releaseHeld()
        await bed.settle()
        await bed.waitShown(before + 1)
        for event in bed.shown[before...] {
            #expect(event.cards.contains { $0.hasSuffix("|d") }, "der gehaltene Lauf (ohne die neue Zeile) wurde zugewiesen")
        }
    }

    /// SH3b (Fehlerklasse „Auslöser = Erfassung“): Ein falscher PIN-Versuch hebt den Sperrzähler, ohne den Sperrstand zu
    /// ändern, während der Nachlauf wartet. Die Erfassung weicht ab, der Lauf wird verworfen (Quittung: nichts
    /// zugewiesen) — und der Auslöser trägt den Zähler, also folgt ein neuer, übernommener Lauf. Ohne den Zähler im
    /// Auslöser bliebe es beim verworfenen Lauf ohne Nachfolger (rot: `lockRevision` aus `TitleListTrigger` entfernen).
    @Test func sh3bARevisionChangeWithoutALockChangeDiscardsTheRunAndStartsANewOne() async throws {
        let bed = try await SearchBed(gateOpen: true, pin: true)
        defer { bed.tearDown() }
        bed.parental.relock()
        try await bed.type("Moon")
        await bed.waitShown(1)
        let epoch = bed.parental.lockEpoch
        let revision = bed.parental.revision
        bed.holdNextRun()
        bed.tick()
        await bed.waitUntilHeld()
        let (shownBefore, searchedBefore) = (bed.shown.count, bed.searched.count)
        let wrong = try #require(ParentalPIN("9999"))
        _ = await bed.parental.verify(wrong)
        try #require(bed.parental.lockEpoch == epoch, "Voraussetzung: kein Sperrwechsel")
        try #require(bed.parental.revision != revision, "Voraussetzung: der Sperrzähler stieg")
        bed.releaseHeld()
        await bed.settle()
        #expect(bed.shown.count == shownBefore, "verworfen: der gehaltene Lauf wurde nicht zugewiesen")
        await bed.waitShown(shownBefore + 1)
        #expect(bed.searched.count == searchedBefore + 1, "genau ein Nachfolger, vom Auslöser gestartet")
    }

    /// SH4: Ausblenden zwischen Lesung und Übernahme: verworfen, **keine eigene Neusuche**; der Tick-Lauf wird übernommen.
    @Test func sh4HidingBetweenReadAndAdoptionIsDiscardedWithoutASelfSearch() async throws {
        let bed = try await SearchBed(gateOpen: true)
        defer { bed.tearDown() }
        try await bed.type("Moon")
        await bed.waitShown(1)
        #expect(streamIDs(try #require(bed.shown.last)) == ["a"])
        bed.holdNextRun()
        bed.tick()
        await bed.waitUntilHeld()
        let (searchesBefore, shownBefore) = (bed.searched.count, bed.shown.count)
        bed.container.mainContext.insert(HiddenGroup(sourceID: bed.sourceID, kind: .vod, groupTitle: "Frei"))
        try bed.container.mainContext.save()
        bed.releaseHeld()
        await bed.settle()
        #expect(bed.shown.count == shownBefore, "die Marke wich ab: nichts zugewiesen")
        #expect(bed.searched.count == searchesBefore, "keine eigene Neusuche der Seite")
        bed.tick()
        await bed.waitShown(shownBefore + 1)
        #expect(bed.searched.count == searchesBefore + 1, "genau der Tick-Lauf")
        #expect(streamIDs(try #require(bed.shown.last)) == ["b"], "der Tick-Lauf kennt die Ausblendung")
    }

    /// Q5: Lässt sich die Marke nicht lesen, sucht die Seite einmal ohne Betriebsart und übernimmt das Basisergebnis —
    /// nicht „Keine Treffer“.
    @Test func q5AnUnreadableMarkSearchesOnceWithoutAModeAndAdoptsTheBase() async throws {
        let bed = try await SearchBed(gateOpen: true)
        defer { bed.tearDown() }
        bed.failMarkReads()
        try await bed.type("Moon")
        await bed.waitShown(1)
        #expect(bed.searched.count == 2 && isGrouping(bed.searched[0]) && !isGrouping(bed.searched[1]))
        #expect(streamIDs(try #require(bed.shown.last)) == ["a", "b"], "Basisergebnis")
    }

    /// SH5: Katalogwechsel ohne PIN startet einen neuen Lauf (der Zähler steht auch ohne Sperre im Auslöser).
    @Test func sh5ACatalogChangeWithoutAPINStartsANewRun() async throws {
        let bed = try await SearchBed(gateOpen: true)
        defer { bed.tearDown() }
        try await bed.type("Moon")
        await bed.waitShown(1)
        DetailCatalogGeneration.shared.bump(sourceID: bed.sourceID)
        bed.parental.noteCatalogChanged()
        await bed.waitShown(2)
        #expect(bed.searched.count == 2)
    }

    /// SH5 (Gegenprobe): Tor zu: derselbe Katalogwechsel startet keinen Lauf. Rot-fähig über das Ereignis „Schlüsselaufgabe
    /// gestartet“ (`keyStarts`): Ein fälschlich geänderter Schlüssel startet sie beim Neuzeichnen, lange vor dem Lauf.
    @Test func sh5bWithTheGateClosedACatalogChangeStartsNoRun() async throws {
        let bed = try await SearchBed(gateOpen: false)
        defer { bed.tearDown() }
        try await bed.type("Moon")
        await bed.waitShown(1)
        await bed.renderPass()
        let starts = bed.keyStarts
        bed.parental.noteCatalogChanged()
        await bed.renderPass()
        #expect(bed.keyStarts == starts, "der Schlüssel ändert sich bei keinem Katalogwechsel")
        #expect(bed.searched.count == 1 && bed.shown.count == 1)
        try await bed.expectKeyTaskSensorAlive(after: starts)
    }

    /// SH6: Tor auf→zu→auf und Schalter aus: je ein neuer Lauf mit der Betriebsart von jetzt.
    @Test func sh6GateAndSwitchChangesStartNewRuns() async throws {
        let bed = try await SearchBed(gateOpen: true)
        defer { bed.tearDown() }
        try await bed.type("Moon")
        await bed.waitShown(1)
        TitleGroupingReadGate.setDebugOverride(false)
        await bed.waitShown(2)
        #expect(!isGrouping(bed.searched.last))
        TitleGroupingReadGate.setDebugOverride(true)
        await bed.waitShown(3)
        #expect(isGrouping(bed.searched.last))
        TitleGroupingUserSetting.setEnabled(false)
        await bed.waitShown(4)
        #expect(!isGrouping(bed.searched.last), "Schalter aus: Basis")
        #expect(bed.searched.count == 4)
    }

    /// SH7: Katalog-, Tor- und Ausblendungswechsel leeren die Treffer nicht; gelöscht wird nur bei greifender Sperre.
    @Test func sh7HitsStayUntilTheNewSearchReturnsAndAreClearedOnlyByAnEnforcingLock() async throws {
        let bed = try await SearchBed(gateOpen: true, pin: true)
        defer { bed.tearDown() }
        try await bed.type("Moon")
        await bed.waitShown(1)
        // Tor auf → zu → auf: Der Auslöser wird `nil` und wieder ein Wert; die Treffer bleiben in beiden Schritten.
        TitleGroupingReadGate.setDebugOverride(false)
        await bed.waitShown(2)
        #expect(bed.clearedCount == 0, "Tor zu: die alten Treffer bleiben")
        bed.holdNextRun()
        TitleGroupingReadGate.setDebugOverride(true)
        await bed.waitUntilHeld()
        #expect(bed.clearedCount == 0, "Tor wieder auf: die alten Treffer bleiben, bis die neue Suche zurückkehrt")
        bed.releaseHeld()
        await bed.waitShown(3)
        // Katalogwechsel
        bed.holdNextRun()
        DetailCatalogGeneration.shared.bump(sourceID: bed.sourceID)
        bed.parental.noteCatalogChanged()
        await bed.waitUntilHeld()
        #expect(bed.clearedCount == 0, "Katalogwechsel: die alten Treffer bleiben")
        bed.releaseHeld()
        await bed.waitShown(4)
        // Ausblendungswechsel (der Nachlauf kommt über den Speicher-Tick)
        bed.holdNextRun()
        bed.container.mainContext.insert(HiddenGroup(sourceID: bed.sourceID, kind: .vod, groupTitle: "Movies EN"))
        try bed.container.mainContext.save()
        bed.tick()
        await bed.waitUntilHeld()
        #expect(bed.clearedCount == 0, "Ausblendungswechsel: die alten Treffer bleiben")
        bed.releaseHeld()
        await bed.waitShown(5)
        bed.parental.relock()
        await bed.waitCleared(1)
        #expect(bed.clearedCount == 1, "greifende Sperre: gelöscht")
    }

    /// Q5 (zweite Prüfung): Sperre A→B→A, während der Rückfall ohne Betriebsart wartet: nichts zugewiesen. Der Rückfall ist
    /// der **zweite** Aufruf des Suchers desselben Laufs; der Haltepunkt greift nach jedem Aufruf.
    @Test func q5ALockRoundTripWhileTheFallbackSearchWaitsIsDiscarded() async throws {
        let bed = try await SearchBed(gateOpen: true, pin: true)
        defer { bed.tearDown() }
        bed.failMarkReads()
        try await bed.type("Orbit")
        await bed.waitShown(1)
        let epochA = bed.parental.lockEpoch
        bed.holdNthCall(2)
        bed.tick()
        await bed.waitUntilHeld()
        let before = bed.shown.count
        bed.parental.relock()
        _ = await bed.parental.verify(try #require(ParentalPIN("1234")))
        try #require(bed.parental.lockEpoch == epochA, "Voraussetzung: der Sperrstand ist wieder A")
        try await bed.insertOrbit()
        bed.releaseHeld()
        await bed.settle()
        await bed.waitShown(before + 1)
        for event in bed.shown[before...] {
            #expect(event.cards.contains { $0.hasSuffix("|d") }, "der gehaltene Rückfall (ohne die neue Zeile) wurde zugewiesen")
        }
    }

    /// L-17: „Alles gesperrt“ in Betriebsart: Der Sucher antwortet leer und ohne Marke; die Seite übernimmt das leere
    /// Ergebnis, statt jeden Lauf zu verwerfen.
    @Test func lockEverythingAdoptsTheEmptyAnswerInsteadOfDiscardingEveryRun() async throws {
        let bed = try await SearchBed(gateOpen: true, lockEverything: true)
        defer { bed.tearDown() }
        try await bed.type("Moon")
        await bed.waitShown(1)
        #expect(bed.shown.last?.cards.isEmpty == true, "leer übernommen, nichts gezeigt")
    }

    /// Ein Lauf, der ohne Betriebsart begann, wird nicht übernommen, wenn sie inzwischen an ist: Er würde den Auslöser der
    /// Seite überschreiben (ungebündelte Karten in Betriebsart).
    @Test func aRunWithoutAModeIsDiscardedWhenTheModeIsOnByNow() async throws {
        let bed = try await SearchBed(gateOpen: false)
        defer { bed.tearDown() }
        try await bed.type("Moon")
        await bed.waitShown(1)
        bed.holdNextRun()
        bed.tick()
        await bed.waitUntilHeld()
        let before = bed.shown.count
        TitleGroupingReadGate.setDebugOverride(true)
        bed.releaseHeld()
        await bed.settle()
        await bed.waitShown(before + 1)
        for event in bed.shown[before...] {
            #expect(streamIDs(event) == ["a"], "kein ungebündeltes Ergebnis nach dem Einschalten")
        }
    }

    /// SH7b: Stempelwechsel im Sucher: Die Seite zeigt die ungebündelten Treffer, nicht die leere Liste.
    @Test func sh7bAStaleStampShowsUnbundledHitsNotAnEmptyList() async throws {
        let bed = try await SearchBed(gateOpen: true)
        defer { bed.tearDown() }
        try bed.makeStampStale()
        try await bed.type("Moon")
        await bed.waitShown(1)
        #expect(streamIDs(try #require(bed.shown.last)) == ["a", "b"])
    }
}

extension SearchBed {
    /// Gegenprobe des Fühlers `keyStarts`: Eine echte Änderung des Suchtextes startet die Schlüsselaufgabe genau einmal.
    /// So ist belegt, dass „unverändert“ nicht an einem toten Fühler hängt.
    func expectKeyTaskSensorAlive(after starts: Int) async throws {
        try await type("Moo")
        await waitKeyStarts(starts + 1)
        #expect(keyStarts == starts + 1, "der Fühler lebt: die Änderung des Suchtextes ist genau ein Start")
    }

    /// Eine weitere Zeile, die der gehaltene Lauf nicht gesehen hat.
    func insertOrbit() async throws {
        container.mainContext.insert(CachedChannel(
            streamID: "d", name: "Quiet Orbit 2", groupTitle: "Frei", kind: .vod, sourceID: sourceID, importOrder: 3,
            generation: try activeGeneration(), titleKey: "t:3"
        ))
        try container.mainContext.save()
    }

    func activeGeneration() throws -> UUID {
        let meta = try #require(try container.mainContext.fetch(FetchDescriptor<CachedSourceMeta>()).first)
        return try #require(meta.activeChannelGeneration(for: .vod))
    }

    func makeStampStale() throws {
        let meta = try #require(try container.mainContext.fetch(FetchDescriptor<CachedSourceMeta>()).first)
        meta.setTitleKeyVersion(0, for: .vod)
        try container.mainContext.save()
    }

    func failMarkReads() {
        struct Failure: Error {}
        SearchProbe.hooks[sourceID]?.markRead = { _, _ in throw Failure() }
    }
}
#endif
