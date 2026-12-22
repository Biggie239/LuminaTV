import SwiftData
import SwiftUI
import Testing
import UIKit
@testable import IPTVModels
import IPTVMetadata
import IPTVSync
@testable import IPTVPlayer_iOS

#if DEBUG
/// B-908 P6-7c-2a: Zahl der Zeile „Favoriten“, Teil 1 (GZ1 bis GZ3, VZ1 bis VZ3, vorbereitete Zahl). Hilfsmittel: `CatalogFavoriteCountHostedSupport.swift`.
@MainActor
@Suite(.serialized) struct CatalogFavoriteCountHostedTests {
    // MARK: GZ1 bis GZ3 (Zählung)

    /// GZ1: Betriebsart und Schreib-Tor offen: zwei Fassungen eines Titels (`a`, `b`) und die entfernte Zeile `x` zählen **eins**.
    /// Rot: die Lesung der Betriebsart durch die Basislesung ersetzen (`star: .base`).
    @Test func gz1OneTitleCountsOnceAcrossVersions() async throws {
        let bed = try await Bed(writeGate: true, stars: ["a", "b", "x"])
        defer { bed.tearDown() }
        await bed.waitShown(1)
        #expect(bed.outcomes.first == .adopted(1))
        #expect(bed.requests.allSatisfy { $0.demand == .count }, "teure Werte erst für den Bedarf: keine Schnappschüsse")
    }

    /// GZ2: Favorit nur über eine entfernte Fassung (`x`): Der Titel zählt, `y` (ohne freie Fassung) nicht; mit **geschlossenem** Schreib-Tor
    /// zählt keine entfernte Fassung.
    @Test(arguments: [(true, 1), (false, 0)])
    func gz2GoneVersionsCountOnlyWithAnOpenWriteGate(open: Bool, expected: Int) async throws {
        let bed = try await Bed(writeGate: open, stars: ["x", "y"])
        defer { bed.tearDown() }
        await bed.waitOutcomes(1)
        #expect(bed.outcomes.first == .adopted(expected))
    }

    /// GZ1 (Basis): Ohne Betriebsart (Nutzerschalter aus) zählt jede Zeile, wörtlich die Basisleser (`a`, `b`).
    @Test func gz1WithoutTheModeEveryRowCounts() async throws {
        let bed = try await Bed(writeGate: true, stars: ["a", "b", "x"])
        defer { bed.tearDown() }
        await bed.waitShown(1)
        TitleGroupingUserSetting.setEnabled(false)
        await bed.redraw()
        await bed.waitShown(2)
        #expect(bed.outcomes.last == .adopted(2) && bed.requests.last?.star.bundles == false)
    }

    /// GZ3: Wechselt **nur** das Schreib-Tor (die Generation des Öffners, über den Wecker, kein anderer Auslöser), liest die Zeile neu, und die
    /// Zahl folgt dem Tor. Rot: `writeGate` aus `CatalogGroupLoadTaskID` nehmen (dann kommt der Lauf nie).
    @Test func gz3AWriteGateChangeAloneStartsANewRun() async throws {
        let bed = try await Bed(writeGate: false, stars: ["x"])
        defer { bed.tearDown() }
        await bed.waitShown(0)
        #expect(bed.outcomes.last == .adopted(0))
        let starts = bed.started
        bed.writeGate = TitleGroupingReleaseGate.Snapshot(isOpen: true, generation: 1)
        TitleGroupingReleaseGate.setDebugWriteOverride(TitleGroupingReleaseGate.debugWriteRawValue) // weckt die Ansicht
        await bed.wait { bed.started > starts }
        await bed.waitShown(1)
        #expect(bed.outcomes.last == .adopted(1))
    }

    // MARK: VZ1, VZ2

    /// VZ1/GZ4: Eine vorbereitete Zahl **aus anderer Betriebsart oder anderem Schreib-Tor** ist nie sichtbar (auch nicht vor der ersten Ladung),
    /// die Ansicht zählt selbst; unter gleicher Betriebsart und gleichem Auftrag bleibt sie ohne Lauf stehen (`settle` übernimmt sie).
    /// Rot: in `TitleFavoriteHeld.value` den Schlüsselvergleich entfernen.
    @Test(arguments: [(false, true), (true, false), (true, true)])
    func vz1APreparedCountIsShownOnlyUnderItsOwnBasis(grouping: Bool, gateOpen: Bool) async throws {
        let bed = try await Bed(writeGate: true, stars: ["a", "b"], prepared: CountPrepared(grouping, gateOpen))
        defer { bed.tearDown() }
        if grouping && gateOpen {
            await bed.wait { bed.kept > 0 }
            #expect(bed.started == 0 && bed.shown.last == .some(1), "gleiche Basis: die vorbereitete Zahl bleibt, kein Zähllauf")
        } else {
            await bed.waitOutcomes(1)
            #expect(bed.shown.first == .some(nil), "fremde Basis: die vorbereitete Zahl war nie sichtbar, auch nicht vor der ersten Ladung")
        }
    }

    /// Weg „Quelle“: Eine vorbereitete Zahl **einer anderen Quelle** (A nach Wechsel zu B) wird nie sichtbar und nie übernommen.
    @Test func aPreparedCountOfAnotherSourceIsNeverShownOrAdopted() async throws {
        var prepared = CountPrepared(true, true)
        prepared.other = true
        let bed = try await Bed(writeGate: true, stars: ["a", "b"], prepared: prepared)
        defer { bed.tearDown() }
        await bed.waitOutcomes(1)
        #expect(bed.kept == 0 && bed.shown.first == .some(nil) && bed.outcomes.first == .adopted(1))
    }

    /// Weg „Ausblendungsmarke“: Weicht die frische Marke von der der Vorbereitung ab (gleiche IDs), wird die vorbereitete Zahl nicht übernommen
    /// (`settle` 6), die Ansicht zählt selbst. Rot: die Marke in `validatePreparedCount` nicht prüfen (`mark: { nil }` → `reading.stand == nil` gleich).
    @Test func aDeviatingHiddenMarkDiscardsThePreparedCount() async throws {
        let bed = try await Bed(
            writeGate: true, stars: ["a", "b"], prepared: CountPrepared(true, true),
            markRead: { _, ids in Set(ids.map { HiddenGroupKey(sourceID: $0, kind: .vod, groupTitle: "Neu") }) }
        )
        defer { bed.tearDown() }
        await bed.waitOutcomes(1)
        #expect(bed.kept == 0 && bed.started >= 1, "die vorbereitete Zahl wurde nicht behalten, die Ansicht zählte selbst")
    }

    /// Weg „Favoritenzeile“: Ändert sich eine Favoritenzeile **mit gleicher ID** zwischen Vorbereitung und Aufbau (Datum), gilt die Zahl nicht.
    /// Rot: `favorites` aus `CatalogCountScope` nehmen.
    @Test func aChangedFavoriteRowWithTheSameIDDiscardsThePreparedCount() async throws {
        var prepared = CountPrepared(true, true)
        prepared.between = { container, _ in
            let context = container.mainContext
            let row = try #require(try context.fetch(FetchDescriptor<FavoriteChannel>()).first)
            row.addedAt = Date(timeIntervalSince1970: 900)
            try context.save()
        }
        let bed = try await Bed(writeGate: true, stars: ["a", "b"], prepared: prepared)
        defer { bed.tearDown() }
        await bed.waitOutcomes(1)
        #expect(bed.kept == 0 && bed.started >= 1)
    }

    /// Weg „Sperre“: Sperrt der Nutzer, während die vorbereitete Zahl steht, ist sie **sofort** unsichtbar (vor jeder Neulesung). Rot:
    /// `permitsData` aus `TitleFavoriteHeld.value` entfernen.
    @Test func aLockHidesThePreparedCountBeforeTheReReadingEnds() async throws {
        let bed = try await Bed(writeGate: true, stars: ["a", "b"], pin: true, prepared: CountPrepared(true, true))
        defer { bed.tearDown() }
        await bed.wait { bed.kept > 0 }
        #expect(bed.shown.last == .some(1))
        bed.afterRead = nil
        try await bed.lockGroup()
        await bed.redraw()
        #expect(bed.shown.contains { $0 == nil } && bed.shown.firstIndex(of: nil).map { $0 > 0 } == true, "nach dem Sperren nicht mehr sichtbar")
    }

    /// Weg „erste Anzeige“: Eine vorbereitete Zahl, die `settle` nicht übernähme (hier: abweichende Marke), ist **nie** sichtbar, auch nicht im ersten
    /// Bild. Rot: `shownCount` zeigt die vorbereitete Zahl ohne Prüfung (`prepared.reading.count`).
    @Test func anUnconfirmedPreparedCountIsNeverShownNotEvenInTheFirstFrame() async throws {
        let bed = try await Bed(
            writeGate: true, stars: ["a", "b"], prepared: CountPrepared(true, true),
            markRead: { _, ids in Set(ids.map { HiddenGroupKey(sourceID: $0, kind: .vod, groupTitle: "Neu") }) }
        )
        defer { bed.tearDown() }
        await bed.waitOutcomes(1)
        #expect(bed.shown.first == .some(nil) && !bed.shown.contains(1), "nie die vorbereitete 1 (die Marke weicht dauerhaft ab, gezählt wird 2)")
    }

    /// Weg „Vorbereitung verbraucht“: Nach der bestätigten Übernahme gilt die Vorbereitung nicht mehr. Ändert sich danach eine Favoritenzeile bei gleicher ID,
    /// bleibt die bestätigte Zahl **bis zum Ergebnis des Nachlaufs** stehen (kein Flackern) und wird dann ersetzt. Rot: die Identität nicht verbrauchen.
    @Test func aConfirmedPreparedCountStaysUntilTheFollowUpRunHasItsResult() async throws {
        let bed = try await Bed(writeGate: true, stars: ["x"], prepared: CountPrepared(true, true))
        defer { bed.tearDown() }
        await bed.wait { bed.kept > 0 }
        #expect(bed.shown.last == .some(1))
        let (release, hold) = AsyncStream.makeStream(of: Void.self)
        bed.afterRead = { for await _ in release { break } }
        let row = try #require(try bed.container.mainContext.fetch(FetchDescriptor<FavoriteChannel>()).first)
        row.titleKey = "t:9"
        try bed.container.mainContext.save()
        await bed.wait { bed.started > 0 }
        #expect(bed.shown.last == .some(1), "während der blockierten Antwort steht der bestätigte Wert")
        hold.yield()
        await bed.waitShown(0)
        #expect(bed.outcomes.last == .adopted(0))
    }

    /// Weg „Datenstand der Lesung“: Ein Katalog-Commit der Quelle oder ein Wechsel des Lese-Tors zwischen Vorbereitung und Aufbau macht die vorbereitete
    /// Zahl ungültig. Rot: `catalogGeneration` bzw. `readMode` aus `PreparedCountKey` entfernen.
    @Test(arguments: [0, 1])
    func aCatalogCommitOrAReadGateChangeAfterThePreparationDiscardsIt(case index: Int) async throws {
        var prepared = CountPrepared(true, true)
        prepared.between = { _, sourceID in
            if index == 0 { DetailCatalogGeneration.shared.bump(sourceID: sourceID) } else { TitleGroupingReadGate.setDebugOverride(true) }
        }
        let bed = try await Bed(writeGate: true, stars: ["a", "b"], prepared: prepared)
        defer { bed.tearDown() }
        await bed.waitOutcomes(1)
        #expect(bed.kept == 0 && bed.shown.first == .some(nil))
    }

    /// VZ1: Nach der ersten Ladung gehört die Zahl, nie mehr der Vorbereitung: vorbereitet 1 (gebündelt), Schalter aus (2) und
    /// wieder ein ergibt wieder 1, nicht die gemerkte Vorbereitung.
    @Test func vz1APreparedCountDoesNotSurviveASettingsRoundTrip() async throws {
        let bed = try await Bed(writeGate: true, stars: ["a", "b"], prepared: CountPrepared(true, true))
        defer { bed.tearDown() }
        await bed.wait { bed.kept > 0 }
        TitleGroupingUserSetting.setEnabled(false)
        await bed.redraw()
        await bed.waitShown(2)
        TitleGroupingUserSetting.reset()
        await bed.redraw()
        await bed.waitOutcomes(2)
        await bed.waitShown(1)
        #expect(bed.shown.last == .some(1) && bed.outcomes.count == 2)
    }
}
#endif
