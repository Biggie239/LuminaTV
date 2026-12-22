import SwiftData
import Testing
import UIKit
import IPTVModels
import IPTVSync
@testable import IPTVPlayer_iOS

#if DEBUG
/// B-908 P6-4a-2 (Plan §30.d CH2, CH6, WX1, WX4, WX5): die echte Startseite (`HomeContent`) im Host mit der Prüfnaht
/// `HomeTitleListProbe` und dem Katalog der Bühne (`HomeBed`): „Moonlit Platform“ in zwei Fassungen (a Frei, b Movies EN,
/// Kennung `t:1`) und „Quiet Orbit“ (c). Jede Aussage hängt an Quittungen des Reihenbaus, nie an Wartezeiten; das Entfernen
/// prüft die **Menge** der markierten Fortschrittszeilen, nie Aufrufe (Plan §30.o F-2). Alle Fixtures sind erfunden.
@MainActor
@Suite(.serialized) struct HomeContinueTitlesPageHostedTests {
    private func seed(_ bed: HomeBed, _ rows: [(String, Double)]) throws {
        for (id, seconds) in rows {
            let row = WatchProgress(streamID: id, sourceID: bed.sourceID, kind: .vod, positionSeconds: 10, durationSeconds: 100)
            row.updatedAt = Date(timeIntervalSince1970: seconds)
            bed.container.mainContext.insert(row)
        }
        try bed.container.mainContext.save()
    }

    private func streams(_ cards: [String]) -> [String] { cards.map { String($0.split(separator: "|").last ?? "") } }

    /// Wartet auf den ersten veröffentlichten Reihenbau nach `index` Quittungen, dessen Weiterschauen-Karten das Urteil
    /// erfüllen (Zwischenstände anderer Auslöser überspringt die Schleife).
    private func waitCards(_ bed: HomeBed, after index: Int, _ matches: ([String]) -> Bool) async -> HomeTitleListProbe.Rebuild? {
        var seen = index
        while let found = await bed.waitPublished(after: seen) {
            if matches(streams(found.continueCards)) { return found }
            guard let position = bed.rebuilds.indices.dropFirst(seen).first(where: { bed.rebuilds[$0].published }) else { return nil }
            seen = position + 1
        }
        return nil
    }

    private func hiddenRows(_ bed: HomeBed) throws -> [String] {
        try bed.container.mainContext.fetch(FetchDescriptor<WatchProgress>())
            .filter(\.hiddenFromContinueWatching).map(\.streamID).sorted()
    }

    private func prepare(gateOpen: Bool, stack: Bool = false) async throws -> (HomeBed, HomeTitleListProbe.Rebuild) {
        let bed = try await HomeBed(gateOpen: gateOpen, stack: stack)
        let first = try #require(await bed.waitPublished())
        let before = bed.rebuilds.count
        try seed(bed, [("b", 300), ("a", 200), ("c", 100)])
        let shown = try #require(await waitCards(bed, after: before) { !$0.isEmpty })
        _ = first
        return (bed, shown)
    }

    /// CH2: Tor auf: eine Karte je Titel in der Reihe, die jüngste Fassung (b) vertritt „Moonlit Platform“ und steht an ihrer
    /// Stelle; die Übersicht zeigt dieselben Karten. Tor zu: drei Karten wie heute.
    @Test func ch2OneCardPerFilmTitleInTheRailAndTheOverview() async throws {
        let (bed, shown) = try await prepare(gateOpen: true, stack: true)
        defer { bed.tearDown() }
        #expect(streams(shown.continueCards) == ["b", "c"])
        let (stream, continuation) = AsyncStream.makeStream(of: [String].self)
        HomeTitleListProbe.hooks[bed.sceneID]?.continueOverview = { continuation.yield($0) }
        let brake = Task {
            try? await Task.sleep(for: .seconds(20))
            continuation.yield(["Notbremse"])
        }
        defer { brake.cancel() }
        shown.openContinueOverview()
        var overview: [String] = []
        for await ids in stream { overview = ids; break }
        #expect(streams(overview) == ["b", "c"])
    }

    @Test func ch2TheGateClosedShowsEveryVersionAsToday() async throws {
        let (bed, shown) = try await prepare(gateOpen: false)
        defer { bed.tearDown() }
        #expect(streams(shown.continueCards) == ["b", "a", "c"])
        #expect(bed.anchorCalls.isEmpty, "ohne Betriebsart kein Ankerabruf der Favoriten")
    }

    /// CH6: Ein Katalogwechsel ohne PIN baut Weiterschauen neu (`titleList` im Fingerabdruck): Verschwindet die Zeile der
    /// Vertreter-Fassung (b) aus dem Katalog, vertritt die ältere (a) den Titel. Der Aufbau muss **wegen des Katalogzählers**
    /// starten (seine Kennung trägt `catalogEpoch: 1`). Rot, wenn der Zähler nicht im Auslöser steht.
    @Test func ch6ACatalogChangeWithoutAPINRebuildsContinueWatching() async throws {
        let (bed, shown) = try await prepare(gateOpen: true)
        defer { bed.tearDown() }
        #expect(streams(shown.continueCards) == ["b", "c"])
        let before = bed.rebuilds.count
        let rows = try bed.container.mainContext.fetch(FetchDescriptor<CachedChannel>(predicate: #Predicate { $0.streamID == "b" }))
        for row in rows { bed.container.mainContext.delete(row) }
        try bed.container.mainContext.save()
        bed.parental.noteCatalogChanged()
        await bed.waitStart(containing: "catalogEpoch: 1")
        let rebuilt = try #require(await waitCards(bed, after: before) { $0 == ["a", "c"] })
        #expect(rebuilt.isGrouping)
    }

    /// WX1: Film entfernen: genau die Fassung der Karte (b) ist markiert; der Titel fehlt danach (die ältere Fassung scheint
    /// nicht durch). Geprüft wird die Menge der markierten Zeilen nach der Quittung des Aufbaus.
    @Test func wx1RemovingAFilmMarksOnlyTheShownVersionAndTheTitleIsGone() async throws {
        let (bed, shown) = try await prepare(gateOpen: true)
        defer { bed.tearDown() }
        let card = try #require(shown.continueCards.first { $0.hasSuffix("|b") })
        let before = bed.rebuilds.count
        shown.hide(card)
        _ = try #require(await waitCards(bed, after: before) { $0 == ["c"] })
        #expect(try hiddenRows(bed) == ["b"])
    }

    /// WX4: Dasselbe bei geschlossenem Tor: dieselbe markierte Menge; die ältere Fassung erscheint wie heute.
    @Test func wx4RemovingAFilmWithTheGateClosedMarksTheSameRow() async throws {
        let (bed, shown) = try await prepare(gateOpen: false)
        defer { bed.tearDown() }
        let card = try #require(shown.continueCards.first { $0.hasSuffix("|b") })
        let before = bed.rebuilds.count
        shown.hide(card)
        _ = try #require(await waitCards(bed, after: before) { $0 == ["a", "c"] })
        #expect(try hiddenRows(bed) == ["b"])
    }

    /// WX5: Erneutes Abspielen einer anderen Fassung (a, über den echten Schreibweg `record`) holt den Titel zurück.
    @Test func wx5PlayingAnotherVersionBringsTheTitleBack() async throws {
        let (bed, shown) = try await prepare(gateOpen: true)
        defer { bed.tearDown() }
        let card = try #require(shown.continueCards.first { $0.hasSuffix("|b") })
        var before = bed.rebuilds.count
        shown.hide(card)
        _ = try #require(await waitCards(bed, after: before) { $0 == ["c"] })
        before = bed.rebuilds.count
        try await WatchProgressRepository.make(modelContainer: bed.container)
            .record(streamID: "a", sourceID: bed.sourceID, kind: .vod, position: 20, duration: 100)
        _ = try #require(await waitCards(bed, after: before) { $0 == ["a", "c"] })
    }
}
#endif
