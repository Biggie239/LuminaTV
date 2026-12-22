import Foundation
import SwiftData
import Testing
import IPTVModels
@testable import IPTVSync
@testable import IPTVPlayer_iOS

#if DEBUG
/// B-908 P6-3b-2 (Plan §30.d FR1–FR11, §30.p): Das Entfernen einer Poster-Karte am echten Favoriten-Tab, mit der Prüfnaht
/// `FavoritesProbe` und dem Schreib-Tor der Auswahl aus der Test-Task. Jede Aussage hängt an Quittungen, Haltern und Zählern.
/// Katalog: „Moonlit Platform“ in zwei Fassungen (a, b), „Quiet Orbit“ (c); Favoriten c, a, b.
@MainActor
@Suite(.serialized) struct FavoritesTitleRemoveHostedTests {
    private func start(
        gateOpen: Bool = true, pin: Bool = false, series: Bool = false, hidden: [String] = []
    ) async throws -> FavoritesBed {
        let bed = try await FavoritesBed(gateOpen: gateOpen, pin: pin, series: series, hidden: hidden)
        await bed.waitLoaded(1)
        return bed
    }

    /// FR1: Schreib-Tor offen: `setTitleFavorite(.off)` entfernt beide Fassungen des Titels.
    @Test func fr1RemovingATitleRemovesAllItsVersions() async throws {
        let bed = try await start()
        defer { bed.tearDown() }
        try bed.remove("b")
        await bed.waitRemoved(1)
        #expect(bed.removed == [.applied] && bed.rows == ["c"])
    }

    /// FR12 (B-908 P7-4): Aus und An des Nutzerschalters zwischen Tipp und Annahme schreibt nichts. Die Tickets entstehen beim Tipp mit
    /// der Epoche von da; ein fremder Halter hält das Nutzerdatentor, der Schalter wechselt zweimal, dann gilt die Annahme im Aktor.
    /// Rot: die Epoche im Repository nicht prüfen (dann verschwinden beide Fassungen).
    @Test func fr12AnOffAndOnBetweenTheTapAndTheAcceptanceWritesNothing() async throws {
        let previous = UserDefaults.standard.object(forKey: TitleGroupingUserSetting.key) as? Bool
        defer { if let previous { TitleGroupingUserSetting.setEnabled(previous) } else { TitleGroupingUserSetting.reset() } }
        TitleGroupingUserSetting.setEnabled(true)
        let bed = try await start()
        defer { bed.tearDown() }
        let holder = TitleFavoriteGateHolder(source: bed.sourceID)
        for _ in 0..<200 where !holder.isHeld { try await Task.sleep(for: .milliseconds(10)) }
        try bed.remove("b")
        for _ in 0..<200 {
            if await SourceWriteGate.syncedUserData.state(sourceID: bed.sourceID).waiting > 0 { break }
            try await Task.sleep(for: .milliseconds(10))
        }
        TitleGroupingUserSetting.setEnabled(false)
        TitleGroupingUserSetting.setEnabled(true)
        await holder.finish()
        await bed.waitRemoved(1)
        #expect(bed.removed != [.applied], "der alte Tipp wird nicht angenommen")
        #expect(bed.rows == ["a", "b", "c"], "keine Fassung verschwindet")
    }

    /// FR2: Schreib-Tor zu: das heutige `toggle` auf dem Anker der Karte, die zweite Fassung bleibt.
    @Test func fr2AClosedWriteGateIsTheTodayPathOnTheCardsAnchor() async throws {
        let bed = try await start()
        defer { bed.tearDown() }
        try bed.remove("b", writeGate: false)
        await bed.waitRemoved(1)
        #expect(bed.removed == [.toggled] && bed.rows == ["a", "c"])
    }

    /// FR3: Sperrwechsel seit der Lesung: nichts geschrieben, die Seite lädt neu. Voraussetzung: Die Kiste des Tickets und die
    /// Erfassung zählen denselben Sperrzähler.
    @Test func fr3ALockChangeSinceTheReadingWritesNothingAndReloads() async throws {
        let bed = try await start(pin: true)
        defer { bed.tearDown() }
        try #require(bed.parental.snapshotBox.reading.revision == bed.parental.revision, "Stopp: zwei verschiedene Zähler")
        let starts = bed.loadStarts
        bed.parental.relock()
        try #require(bed.parental.snapshotBox.reading.revision == bed.parental.revision, "Stopp: zwei verschiedene Zähler")
        try bed.remove("b")
        await bed.waitRemoved(1)
        #expect(bed.removed == [.stale] && bed.rows == ["a", "b", "c"])
        await bed.waitUntilStarts(starts + 1)
    }

    /// FR4: Ausblenden seit der Lesung: wie FR3 (Marke der Lesung gegen die Marke von jetzt).
    @Test func fr4HidingSinceTheReadingWritesNothing() async throws {
        let bed = try await start()
        defer { bed.tearDown() }
        try bed.hide("Movies EN")
        try bed.remove("b")
        await bed.waitRemoved(1)
        #expect(bed.removed == [.stale] && bed.rows == ["a", "b", "c"])
    }

    /// FR5 und FR9: Neuer Katalogstand der Art (ohne Zähler): Das Repository lehnt mit `.deck` ab, nichts wird gelöscht, und die
    /// Seite lädt **ausdrücklich** neu (kein Schlüsselwechsel im Spiel).
    @Test func fr5And9ACatalogChangeIsRejectedAndTheTabReloadsExplicitly() async throws {
        let bed = try await start()
        defer { bed.tearDown() }
        let starts = bed.loadStarts
        try bed.replaceGeneration()
        try bed.remove("b")
        await bed.waitRemoved(1)
        #expect(bed.removed == [.failed([.rejected(.deck)])] && bed.rows == ["a", "b", "c"])
        await bed.waitUntilStarts(starts + 1)
    }

    /// FR6 (L-8): Unter Sperre zeigt der Tab nur die freie Fassung `a`. Das Entfernen löscht nur die Zeilen des freien Decks;
    /// die Zeile der gesperrten Fassung `b` bleibt und ist nach dem Entsperren als Karte wieder da.
    @Test func fr6ALockedRowStaysAndComesBackAfterUnlocking() async throws {
        let bed = try await start(pin: true)
        defer { bed.tearDown() }
        try await bed.lockGroup("Movies EN")
        await bed.waitCards { $0 == ["c", "a"] }
        try bed.remove("a")
        await bed.waitRemoved(1)
        #expect(bed.removed == [.applied] && bed.rows == ["b", "c"])
        try await bed.unlock()
        await bed.waitCards { $0 == ["c", "b"] }
    }

    /// FR7: Doppeltipp, beide Tickets vor dem Tor: Die ältere Runde ist entwertet (zuerst abgelehnt), die jüngere schreibt.
    /// Die Reihenfolge der Ergebnisse zeigt, dass jeder Tipp eine Runde eröffnet.
    @Test func fr7ADoubleTapOpensARoundEachAndOnlyTheLatestWrites() async throws {
        let bed = try await start()
        defer { bed.tearDown() }
        let holder = TitleFavoriteGateHolder(source: bed.sourceID)
        while !holder.isHeld { await Task.yield() }
        try bed.remove("b")
        try bed.remove("b")
        await holder.finish()
        await bed.waitRemoved(2)
        #expect(bed.removed == [.failed([.rejected(.round)]), .applied])
        #expect(bed.rows == ["c"])
    }

    /// FR8: Die Marke von jetzt lässt sich nicht lesen: nichts geschrieben, die Seite lädt neu.
    @Test func fr8AnUnreadableMarkWritesNothingAndReloads() async throws {
        let bed = try await start()
        defer { bed.tearDown() }
        let starts = bed.loadStarts
        bed.failMarkReads()
        try bed.remove("b")
        await bed.waitRemoved(1)
        #expect(bed.removed == [.stale] && bed.rows == ["a", "b", "c"])
        await bed.waitUntilStarts(starts + 1)
    }

    /// FR10: Ein Eintrag ohne Identität (Fassung aus ausgeblendeter Kategorie): das heutige `toggle` auf dem eigenen Anker,
    /// auch bei offenem Schreib-Tor; die Fassung `b` desselben Titels bleibt.
    @Test func fr10AnEntryWithoutAnIdentityIsTheTodayPathEvenWithAnOpenWriteGate() async throws {
        let bed = try await start(hidden: ["Frei"])
        defer { bed.tearDown() }
        #expect(bed.cards == ["c", "a", "b"])
        try bed.remove("a")
        await bed.waitRemoved(1)
        #expect(bed.removed == [.toggled] && bed.rows == ["b", "c"])
    }

    /// FR11: Eine Lesung ohne Marke (Marke nicht lesbar, Basisleser): das Entfernen wirkt über `toggle`, ohne Vergleich.
    @Test func fr11AReadingWithoutAMarkIsRemovedByTheTodayPathWithoutAComparison() async throws {
        let bed = try await FavoritesBed(gateOpen: true)
        defer { bed.tearDown() }
        bed.failMarkReads()
        await bed.waitLoaded(1)
        #expect(bed.loaded.last?.outcome == .fallback)
        try bed.remove("b")
        await bed.waitRemoved(1)
        #expect(bed.removed == [.toggled] && bed.rows == ["a", "c"])
    }

    /// Bedingung 1: Die Löschmenge bestimmt das Repository beim Schreiben. Eine dritte Fassung, die nach der
    /// Lesung dazukam, verschwindet mit, obwohl der gelesene Eintrag sie nicht kannte.
    @Test func theDeleteSetIsDeterminedFreshAtWritingTime() async throws {
        let bed = try await start()
        defer { bed.tearDown() }
        try bed.addThirdVersion()
        try bed.remove("b")
        await bed.waitRemoved(1)
        #expect(bed.removed == [.applied] && bed.rows == ["c"], "auch die neue Fassung d ist weg")
    }

    /// §30.p: Ein verschmolzener Serien-Eintrag (Stream- und Verzeichnisform) entfernt beide Decks (Vereinigung der Löschmengen).
    @Test func aMergedSeriesEntryRemovesBothDecks() async throws {
        let bed = try await start(series: true)
        defer { bed.tearDown() }
        #expect(bed.cards == ["x"], "eine Karte für beide Formen")
        try bed.remove("x")
        await bed.waitRemoved(1)
        #expect(bed.removed == [.applied] && bed.rows.isEmpty)
    }

    /// Bedingung 2: Scheitert eines der zwei Tickets, meldet das andere keinen Teilerfolg; die Seite lädt neu.
    @Test func aFailingSecondTicketReportsNoPartialSuccessAndReloads() async throws {
        let bed = try await start(series: true)
        defer { bed.tearDown() }
        let starts = bed.loadStarts
        try bed.changeDirectoryTitleKey()
        try bed.remove("x")
        await bed.waitRemoved(1)
        guard case .failed(let outcomes)? = bed.removed.first else {
            Issue.record("ein Teilerfolg wurde als Erfolg gemeldet: \(bed.removed)")
            return
        }
        #expect(outcomes.first == .applied && outcomes.count == 2, "das Stream-Ticket lief, das Verzeichnis-Ticket scheiterte")
        await bed.waitUntilStarts(starts + 1)
        #expect(bed.rows == ["dir:m"], "übrig bleibt die Verzeichniszeile; die Seite zeigt sie wieder als Karte")
    }
}
#endif
