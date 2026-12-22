import SwiftData
import Testing
import IPTVModels
import IPTVSync
@testable import IPTVPlayer_iOS

#if DEBUG
/// B-908 P6-2 (Plan §30.d SH8–SH13, am echten Auslöser der Seite): Der gruppierte Listen-Tipp auf der gehosteten
/// Suchseite bei **offenem** Lese-Tor, mit dem Leser-Haken der Prüfnaht. Die Seite füllt die Hände selbst (Zähler der
/// Liste, angezeigte Karte, Ausblendungen der Quelle, Welt, freie Ziele); jede Aussage hängt an Quittungen und Zählern.
@MainActor
@Suite(.serialized) struct SearchTitleListTapHostedTests {
    private func card(_ shown: SearchProbe.Shown, _ streamID: String) throws -> String {
        try #require(shown.cards.first { $0.hasSuffix("|\(streamID)") })
    }

    private func start(remembered: String = "b") async throws -> (SearchBed, SearchProbe.Shown) {
        let bed = try await SearchBed(gateOpen: true)
        bed.holdReader(result: bed.deck(remembered: remembered))
        try await bed.type("Moon")
        await bed.waitShown(1)
        return (bed, try #require(bed.shown.last))
    }

    /// SH8 (Seite): Tipp auf die gezeigte Karte `a`; der Leser liefert die gemerkte Fassung `b`: Das Ziel ist `b`.
    @Test func sh8ThePageOpensTheRememberedVersionOfTheTitle() async throws {
        let (bed, shown) = try await start()
        defer { bed.tearDown() }
        shown.tap(try card(shown, "a"))
        await bed.waitForReader()
        #expect(shown.targets().movie == nil, "bis der Leser antwortet, ist kein Ziel gesetzt")
        bed.releaseReader()
        await bed.waitTapsEnded(1)
        #expect(shown.targets().movie == "b")
    }

    /// SH10b (Seite): Die Gruppe der gewählten Fassung ist ausgeblendet: Der Basisweg der angetippten Karte gilt.
    @Test func sh10bThePageFallsBackToTheTappedCardWhenTheTargetGroupIsHidden() async throws {
        let (bed, shown) = try await start()
        defer { bed.tearDown() }
        bed.container.mainContext.insert(HiddenGroup(sourceID: bed.sourceID, kind: .vod, groupTitle: "Movies EN"))
        try bed.container.mainContext.save()
        shown.tap(try card(shown, "a"))
        await bed.waitForReader()
        bed.releaseReader()
        await bed.waitTapsEnded(1)
        #expect(shown.targets().movie == "a", "Fassung b ist ausgeblendet: der Basisweg der Karte, kein Blatt")
    }

    /// SH10 (Seite): Ausblenden, während der Leser wartet: Der Fingerabdruck im Auslöser entwertet den Auftrag.
    @Test func sh10HidingWhileTheReaderWaitsSetsNoTargetOnThePage() async throws {
        let (bed, shown) = try await start()
        defer { bed.tearDown() }
        shown.tap(try card(shown, "a"))
        await bed.waitForReader()
        bed.container.mainContext.insert(HiddenGroup(sourceID: bed.sourceID, kind: .vod, groupTitle: "Irgendeine"))
        try bed.container.mainContext.save()
        bed.releaseReader()
        await bed.waitTapsEnded(1)
        #expect(shown.targets() == SearchProbe.Targets(), "kein Ziel")
    }

    /// SH13 (Seite): Eine neue Trefferliste (derselbe Titel, neue Zuweisung), während der Leser wartet, entwertet den Tipp:
    /// Der Zähler der Liste ist Teil des Auslösers.
    @Test func sh13ANewListWhileTheReaderWaitsSetsNoTargetOnThePage() async throws {
        let (bed, shown) = try await start()
        defer { bed.tearDown() }
        shown.tap(try card(shown, "a"))
        await bed.waitForReader()
        bed.tick()
        await bed.waitShown(2)
        #expect(bed.shown.last?.hitsGeneration == shown.hitsGeneration + 1, "Voraussetzung: eine neue Zuweisung derselben Karte")
        bed.releaseReader()
        await bed.waitTapsEnded(1)
        #expect(shown.targets() == SearchProbe.Targets(), "kein Ziel")
    }

    /// Eine Karte, die nicht mehr angezeigt wird, startet keinen Auftrag und keinen Leser; ein Tipp auf die gezeigte Karte
    /// danach läuft (kein belegtes Reservierungsfach).
    @Test func aCardThatIsNotShownAnymoreStartsNoReaderOnThePage() async throws {
        let (bed, stale) = try await start()
        defer { bed.tearDown() }
        try await bed.type("Quiet")
        await bed.waitShown(2)
        let current = try #require(bed.shown.last)
        stale.tap(try card(stale, "a"))
        current.tap(try card(current, "c"))
        await bed.waitForReader()
        guard case .film(let rows)? = bed.readerCalls.first else {
            Issue.record("kein Leseraufruf der gezeigten Karte")
            return
        }
        #expect(bed.readerCalls.count == 1 && rows.map(\.streamID) == ["c"], "nur die gezeigte Karte erreicht den Leser")
        bed.releaseReader()
        await bed.waitTapsEnded(1)
    }
}
#endif
