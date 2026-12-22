import Foundation
import SwiftData
import Testing
@testable import IPTVModels
@testable import IPTVSync
@testable import IPTVPlayer_iOS

#if DEBUG
extension FavoritesBed {
    /// Der Tab liest ab jetzt das echte Schreib-Tor (den Debug-Öffner und seinen Wecker) statt des Standes der Bühne.
    func useRealWriteGate() { FavoritesProbe.hooks[sourceID]?.writeGate = nil }

    /// Die Gruppenlesung des Tabs wirft bei den nächsten `count` Aufrufen einen Lesefehler (die Basislesung des Rückfalls ist ein Aufruf
    /// wie jeder andere); danach läuft die echte Lesung.
    func failGroupReads(_ count: Int) {
        struct Failure: Error {}
        var remaining = count
        FavoritesProbe.hooks[sourceID]?.groupRead = { _ in
            guard remaining > 0 else { return nil }
            remaining -= 1
            throw Failure()
        }
    }
}

/// B-908 G2 (Plan §30.r.11 ÜV2, ÜV2b, ÜV6, ÜV7 bis ÜV7d am echten Tab): Der Tab übernimmt jede Gruppenlesung über `TitleFavoriteSettle`.
/// Jede Aussage hängt an Quittungen, Haltern und Zählern, nie an Fristen. Welche der Prüfungen (Abbruch, Sperre, Schlüssel) einen
/// verworfenen Lauf zuerst fasst, hängt vom Neuzeichnen ab; die Aussage der Tests ist „verworfen, nichts übernommen, Nachfolger vom
/// Schlüssel“. Die Reihenfolge der Prüfungen selbst belegen die Wert-Tests (`TitleFavoriteSettleTests`).
@MainActor
@Suite(.serialized) struct FavoritesTitleSettleHostedTests {
    private func ids(_ loaded: FavoritesProbe.Loaded?) -> [String] {
        (loaded?.cards ?? []).map { String($0.split(separator: "/").last ?? "") }
    }

    private func wasSuperseded(_ outcome: FavoritesLoadOutcome?) -> Bool {
        switch outcome {
        case .discarded(.cancelled), .discarded(.lock), .discarded(.replaced): true
        default: false
        }
    }

    // MARK: ÜV2

    /// ÜV2 (E47): Scheitert die Gruppenlesung des aktuellen Laufs, zeigt der Tab die **Einzelkarten** der Basislesung (jede Zeile eine
    /// Karte, „zuletzt favorisiert zuerst“), nicht eine leere Liste. Rot: `.needsBase` im Fehlerzweig von `settle` durch `.adopt` einer
    /// leeren Lesung ersetzen (der alte `try?`-Weg).
    @Test func uv2AReadFailureShowsTheSingleCardsInsteadOfAnEmptyList() async throws {
        let bed = try await FavoritesBed(gateOpen: true)
        defer { bed.tearDown() }
        // Erst das Anfangsladen abwarten: Sonst kann es den einen Lesefehler verbrauchen, der dem zweiten Lauf gilt.
        await bed.waitLoaded(1)
        bed.failGroupReads(1)
        bed.changeCatalog()
        await bed.waitLoaded(2)
        let fallback = try #require(bed.loaded.last)
        #expect(fallback.outcome == .fallback && bed.baseReads == 1, "Läufe: \(bed.loaded.map(\.outcome)), Basislesungen: \(bed.baseReads)")
        #expect(ids(fallback) == ["c", "a", "b"], "Einzelkarten, nicht leer und nicht gebündelt")
    }

    /// ÜV2b: Scheitert auch die Basislesung, ist der Lauf `.baseFailed`: **kein** weiterer Lauf (kein Nachfolger aus dem Ladezähler), und
    /// der Tab zeigt den heutigen Zustand des Basiswegs bei Lesefehler (**tatsächlich leer**, nicht die alte Liste). Rot: bei `.baseFailed` den
    /// Ladezähler erhöhen (Nachfolger) bzw. das Leeren (`showAfterBaseFailure`) weglassen.
    @Test func uv2bASecondReadFailureSetsNoSuccessor() async throws {
        let bed = try await FavoritesBed(gateOpen: true)
        defer { bed.tearDown() }
        await bed.waitLoaded(1)
        try #require(!(bed.loaded.last?.shownCards.isEmpty ?? true), "Voraussetzung: vorher zeigt der Tab Karten")
        bed.failGroupReads(2)
        bed.changeCatalog()
        await bed.waitLoaded(2)
        #expect(bed.loaded.last?.outcome == .discarded(.baseFailed))
        #expect(bed.loaded.last?.shownCards.isEmpty == true, "heutiger Zustand des Basiswegs bei Lesefehler: leer geladen, nicht die alte Liste")
        let starts = bed.loadStarts
        await bed.settle()
        #expect(bed.loadStarts == starts && bed.loaded.count == 2, "kein Nachfolger aus dem Ladezähler")
        // Der nächste echte Auslöser versucht es neu und gelingt.
        bed.changeCatalog()
        await bed.waitLoaded(3)
        #expect(bed.loaded.last?.outcome == .adopted && ids(bed.loaded.last) == ["c", "b"])
    }

    // MARK: ÜV4b

    /// ÜV4b: Weicht die Marke **dauerhaft** ab (jede frische Marke ist eine andere), gibt es genau eine Wiederholung, danach die Basis
    /// (Einzelkarten); der Ladezähler setzt die Grenze nicht zurück. Rot: `TitleFavoriteRetry` am Ladezähler statt am fachlichen Schlüssel.
    @Test func uv4bAPermanentlyDeviatingMarkRetriesOnceAndThenFallsBack() async throws {
        let bed = try await FavoritesBed(gateOpen: true)
        defer { bed.tearDown() }
        await bed.waitLoaded(1)
        var reads = 0
        FavoritesProbe.hooks[bed.sourceID]?.markRead = { [sourceID = bed.sourceID] _, _ in
            reads += 1
            return [HiddenGroupKey(sourceID: sourceID, kind: .vod, groupTitle: "Dauerhaft \(reads)")]
        }
        bed.changeCatalog()
        await bed.waitLoaded(3)
        #expect(bed.loaded[1].outcome == .discarded(.retry), "genau eine Wiederholung")
        #expect(bed.loaded[2].outcome == .fallback && ids(bed.loaded[2]) == ["c", "a", "b"], "danach die Basis: Einzelkarten")
        #expect(bed.loadStarts == 3 && bed.baseReads == 1)
    }

    // MARK: Auftragszugehörigkeit an der Schreibstelle

    /// Die Prüfung greift **ohne** SwiftUI-Abbruch: Die Änderung geschieht synchron in der Prüfnaht nach der Lesung, bevor die Übernahme prüft
    /// (kein Suspendierungspunkt dazwischen, der Tab kann seine Aufgabe nicht vorher abbrechen).
    private func holdingChange(_ bed: FavoritesBed, _ change: @escaping () throws -> Void) async throws {
        await bed.waitLoaded(1)
        var done = false
        bed.duringRead = {
            guard !done else { return }
            done = true
            try? change()
        }
    }

    /// Weg 1 (Favoritenzeile mit gleicher ID): Ändert sich Anker, Kennung oder Datum einer bestehenden Zeile zwischen Lesung und Übernahme,
    /// wird die alte Lesung nicht übernommen (`.replaced`), und der Nachfolger zeigt die neue Karte. Ohne die Werte im Abdruck (nur IDs) wäre
    /// die alte Liste `[c, b]` übernommen worden. Rot: `FavoriteRowSignature` ohne `addedAt`.
    @Test func aChangedFavoriteRowWithTheSameIDDiscardsTheReadingAndLoadsTheNewCards() async throws {
        let bed = try await FavoritesBed(gateOpen: true)
        defer { bed.tearDown() }
        try await holdingChange(bed) {
            let context = bed.container.mainContext
            let row = try #require(try context.fetch(FetchDescriptor<FavoriteChannel>()).first { $0.channelStreamID == "b" })
            row.addedAt = Date(timeIntervalSince1970: 500)
            try context.save()
        }
        bed.changeCatalog()
        await bed.waitLoaded(2)
        #expect(bed.loaded[1].outcome == .discarded(.replaced), "die Übernahmestelle erkennt die geänderte Zeile selbst")
        await bed.waitCards { $0 == ["c", "a"] }
        #expect(bed.cards == ["c", "a"], "der Nachfolger zeigt die neue Ordnung: frühester Stern des Titels ist jetzt a")
    }

    /// Weg 2 (Import öffnet zwischen Lesung und Übernahme), Erfolg: Der Rücklauf ändert weder Anzeige noch Wiederholungszähler (kein
    /// `.retry`, obwohl die Marke abweicht). Rot: `importPresented` aus `FavoritesRunExtra` nehmen.
    @Test func anImportOpeningDuringTheReadingDiscardsASuccessfulReading() async throws {
        let bed = try await FavoritesBed(gateOpen: true)
        defer { bed.tearDown() }
        await bed.waitLoaded(1)
        FavoritesProbe.hooks[bed.sourceID]?.markRead = { [sourceID = bed.sourceID] _, _ in
            [HiddenGroupKey(sourceID: sourceID, kind: .vod, groupTitle: "Abweichend")]
        }
        var done = false
        bed.duringRead = { if !done { done = true; bed.importController.isPresented = true } }
        let before = bed.loaded.last?.shownCards
        bed.changeCatalog()
        await bed.waitLoaded(2)
        #expect(bed.loaded[1].outcome == .discarded(.replaced), "weder Übernahme noch Wiederholung")
        #expect(bed.loaded[1].shownCards == before, "die Anzeige bleibt unberührt")
        #expect(bed.baseReads == 0)
        bed.importController.isPresented = false
    }

    /// Weg 2b (Import), Fehler: Der Fehler eines ersetzten Laufs startet keinen Basisrückfall. Rot: `importPresented` aus dem Extra nehmen
    /// (dann beginnt der Rückfall: `baseReads == 1`).
    @Test func anImportOpeningDuringAFailingReadingStartsNoFallback() async throws {
        let bed = try await FavoritesBed(gateOpen: true)
        defer { bed.tearDown() }
        await bed.waitLoaded(1)
        bed.failGroupReads(1)
        var done = false
        bed.duringRead = { if !done { done = true; bed.importController.isPresented = true } }
        bed.changeCatalog()
        await bed.waitLoaded(2)
        #expect(bed.loaded[1].outcome == .discarded(.replaced) && bed.baseReads == 0)
        bed.importController.isPresented = false
    }

    /// Weg 3 (Quellbestand): Verschwindet die Quelle zwischen Lesung und Übernahme, ist der Lauf ersetzt, auch bei gleicher aktiver Quell-ID.
    /// Rot: `sourceIDs` aus dem Extra nehmen.
    @Test func aChangedSourceSetDuringTheReadingDiscardsTheReading() async throws {
        let bed = try await FavoritesBed(gateOpen: true)
        defer { bed.tearDown() }
        try await holdingChange(bed) {
            let context = bed.container.mainContext
            for source in try context.fetch(FetchDescriptor<Source>()) { context.delete(source) }
            try context.save()
        }
        bed.changeCatalog()
        await bed.waitLoaded(2)
        #expect(bed.loaded[1].outcome == .discarded(.replaced))
    }

    /// Weg 4 am echten Tab: A verbraucht seine Wiederholung; die Gruppierung wird ausgeschaltet und vor dem Ende irgendeiner
    /// Einzelkartenlesung wieder eingeschaltet (hier: bei geöffnetem Import beginnt gar keine Lesung, der Austritt wird trotzdem beobachtet).
    /// Nach dem Schließen des Imports bekommt A wieder genau eine Wiederholung. Rot: den Aufruf von `noteGroupingMode` in `runLoad` entfernen
    /// (dann ist die erste Quittung `.fallback`). Der Nutzerschalter (nicht das Lese-Tor: dessen Generation ändert den fachlichen Auftrag von selbst) lässt den Auftrag nach der Rückkehr gleich; es wird nie auf eine Quittung des Moduswechsels gewartet.
    @Test func leavingTheGroupingModeBeforeAnyBaseReadingEndsResetsTheRetryBoundary() async throws {
        let bed = try await FavoritesBed(gateOpen: true)
        defer { bed.tearDown() }
        await bed.waitLoaded(1)
        var reads = 0
        FavoritesProbe.hooks[bed.sourceID]?.markRead = { [sourceID = bed.sourceID] _, _ in
            reads += 1
            return [HiddenGroupKey(sourceID: sourceID, kind: .vod, groupTitle: "Dauerhaft \(reads)")]
        }
        bed.changeCatalog()
        await bed.waitLoaded(3) // [adopted, retry, fallback]: A hat seine Wiederholung verbraucht
        try #require(bed.loaded.count >= 3 && bed.loaded[2].outcome == .fallback, "Quittungen: \(bed.loaded.map(\.outcome))")
        await bed.waitRedraw(afterLoad: 3)
        bed.importController.isPresented = true
        await bed.settle()
        TitleGroupingUserSetting.setEnabled(false)
        await bed.settle()
        TitleGroupingUserSetting.setEnabled(true)
        await bed.settle()
        let before = bed.loaded.count
        bed.importController.isPresented = false
        await bed.waitLoaded(before + 1)
        try #require(bed.loaded.count > before, "Quittungen: \(bed.loaded.map(\.outcome))")
        #expect(bed.loaded[before].outcome == .discarded(.retry), "neuer Auftrag: wieder genau eine Wiederholung")
    }

    // MARK: ÜV6

    /// ÜV6: Wechselt die **Generation** des Schreib-Tors bei gleichem Öffnungsstand (ein weiterer „Nein“ des Debug-Öffners), beginnt ein
    /// neuer Lauf ohne fremden Auslöser. Rot: die Generation aus dem Wecker (`debugWriteWake`) nicht lesen (dann kommt der Lauf nie).
    @Test func uv6TheWriteGateGenerationAloneStartsANewLoad() async throws {
        let bed = try await FavoritesBed(gateOpen: true)
        let before = TitleGroupingReleaseGate.debugWriteRawValue
        defer { bed.tearDown(); TitleGroupingReleaseGate.setDebugWriteOverride(before) }
        await bed.waitLoaded(1)
        await bed.waitRedraw(afterLoad: 1)
        bed.useRealWriteGate()
        var starts = bed.loadStarts
        TitleGroupingReleaseGate.setDebugWriteOverride(false)
        await bed.waitUntilStarts(starts + 1) // Wechsel von der Bühne zum echten Tor
        await bed.waitLoaded(2)
        await bed.waitRedraw(afterLoad: 2)
        starts = bed.loadStarts
        let gateBefore = TitleGroupingReleaseGate.snapshot
        TitleGroupingReleaseGate.setDebugWriteOverride(false) // gleicher Öffnungsstand, nur die Generation steigt
        try #require(TitleGroupingReleaseGate.snapshot.isOpen == gateBefore.isOpen && TitleGroupingReleaseGate.snapshot.generation != gateBefore.generation)
        await bed.waitUntilStarts(starts + 1)
        await bed.waitLoaded(3)
        #expect(bed.loaded.last?.outcome == .adopted)
    }

    /// B-985: Wechselt der Ladeschlüssel (hier nur die Generation des Schreib-Tors) mehrmals im selben Bild, lädt der Tab am Ende mit dem
    /// letzten Stand und übernimmt ihn. Rot: `.task(id: LoadTaskID(…))` statt `restartingTask` (SwiftUI verwirft ab dem dritten Wechsel je
    /// Bild den Neustart endgültig, der letzte Stand würde nie gelesen).
    @Test(arguments: [3, 10]) func manyKeyChangesInOneFrameEndWithALoadForTheLast(changes: Int) async throws {
        let bed = try await FavoritesBed(gateOpen: true, writeGateOpen: true)
        let before = TitleGroupingReleaseGate.debugWriteRawValue
        defer { bed.tearDown(); TitleGroupingReleaseGate.setDebugWriteOverride(before) }
        await bed.waitLoaded(1)
        var generations: [Int] = []
        FavoritesProbe.hooks[bed.sourceID]?.groupRead = { request in
            generations.append(request.star.writeGate.generation)
            return nil
        }
        for generation in 1...changes {
            bed.writeGate = TitleGroupingReleaseGate.Snapshot(isOpen: true, generation: generation)
            TitleGroupingReleaseGate.setDebugWriteOverride(before) // gleicher Wert, nur der Wecker läutet
            await Task.yield()
        }
        let deadline = ContinuousClock.now + .seconds(5)
        while generations.last != changes || bed.loaded.last?.outcome != .adopted || bed.loaded.count < 2, ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(5))
        }
        #expect(generations.last == changes, "gelesen unter: \(generations)")
        #expect(bed.loaded.count >= 2 && bed.loaded.last?.outcome == .adopted, "Quittungen: \(bed.loaded.map(\.outcome))")
    }

    // MARK: ÜV7

    private func lockedBed(gone: Bool = true) async throws -> FavoritesBed {
        let bed = try await FavoritesBed(gateOpen: true, pin: true, gone: gone, writeGateOpen: true)
        await bed.waitLoaded(1)
        return bed
    }

    /// ÜV7 (Jugendschutz): Greift die Sperre, **während** die Lesung wartet, wird die Lesung nicht übernommen; nach dem Nachfolger sind die
    /// entfernten Fassungen weg („Quiet Orbit“ und „Orbit Gate“ fehlen), obwohl das Schreib-Tor offen ist. Rot: `permitsData`-Schritt aus
    /// `TitleFavoriteSettle` entfernen und die Abbruchprüfung nicht haben (beides greift hier; die Einzelrot-Belege stehen im Wert-Test).
    @Test func uv7ALockDuringTheReadingDropsTheGoneCards() async throws {
        let bed = try await lockedBed()
        defer { bed.tearDown() }
        try #require(bed.cards.contains("y"), "Voraussetzung: entsperrt zeigt der Tab die Karte „nur entfernt“")
        bed.holdNextRead()
        bed.changeCatalog()
        await bed.waitUntilHeld()
        try await bed.lockGroup("Frei")
        bed.releaseHeld()
        await bed.waitLoaded(2)
        #expect(wasSuperseded(bed.loaded[1].outcome) && bed.loaded[1].cards.isEmpty, "die Lesung unter alter Sperre wird nicht übernommen")
        await bed.waitCards { $0 == ["b"] }
        #expect(bed.cards == ["b"])
    }

    /// ÜV7b: Greift die Sperre während des Basis-Rückfalls, wird auch er nicht übernommen.
    @Test func uv7bALockDuringTheFallbackIsNotAdopted() async throws {
        let bed = try await lockedBed(gone: false)
        defer { bed.tearDown() }
        bed.failMarkReads()
        bed.holdNextFallback()
        bed.changeCatalog()
        await bed.waitUntilHeld()
        try await bed.lockGroup("Frei")
        bed.releaseHeld()
        await bed.waitLoaded(2)
        #expect(wasSuperseded(bed.loaded[1].outcome) && bed.loaded[1].cards.isEmpty && bed.baseReads >= 1)
    }

    /// ÜV7c: Sperre A→B→A während der Lesung: verworfen; ein Nachfolger vom Ladeschlüssel (Sperrzähler) übernimmt.
    @Test func uv7cALockRoundTripDuringTheReadingIsDiscardedAndFollowed() async throws {
        let bed = try await lockedBed()
        defer { bed.tearDown() }
        bed.holdNextRead()
        bed.changeCatalog()
        await bed.waitUntilHeld()
        try await bed.lockRoundTrip()
        bed.releaseHeld()
        await bed.waitLoaded(2)
        #expect(wasSuperseded(bed.loaded[1].outcome) && bed.loaded[1].cards.isEmpty)
        // Sperren und Entsperren sind zwei Wechsel: Je nach Neuzeichnen wird noch ein Zwischenlauf verworfen.
        await bed.waitAdopted()
        #expect(bed.loaded.last?.outcome == .adopted, "Läufe: \(bed.loaded.map(\.outcome))")
    }

    /// ÜV7d: Bei abgeschalteter Gruppierung (Lese-Tor zu) gilt der Basisweg wie heute: Sperrt der Nutzer eine Kategorie, fällt ihre Karte
    /// weg; der Tab betritt den Weg der Titel-Liste nie.
    @Test func uv7dWithGroupingOffALockStillHidesTheLockedCards() async throws {
        let bed = try await FavoritesBed(gateOpen: false, pin: true)
        defer { bed.tearDown() }
        await bed.waitLoaded(1)
        try #require(ids(bed.loaded.last) == ["c", "a", "b"])
        try await bed.lockGroup("Frei")
        await bed.waitCards { $0 == ["b"] }
        #expect(bed.cards == ["b"] && bed.loadStarts == 0)
    }
}
#endif
