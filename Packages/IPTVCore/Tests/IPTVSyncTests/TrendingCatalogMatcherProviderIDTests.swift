import Foundation
import SwiftData
import Testing
import IPTVModels
@testable import IPTVSync

/// B-902 PR 6: Der Trend-Abgleich trifft **zuerst exakt über die Anbieter-Kennung** (TMDB-Nummer der
/// Katalogzeile) und erst danach über Titel und Jahr.
@Suite("TrendingCatalogMatcher · Anbieter-Kennung")
@MainActor
struct TrendingCatalogMatcherProviderIDTests {
    private func makeContainer() throws -> ModelContainer {
        try ModelContainerFactory.makeInMemoryContainer()
    }

    private func insert(_ container: ModelContainer, _ channel: CachedChannel) throws {
        container.mainContext.insert(channel)
        try container.mainContext.save()
    }

    private func insertSource(_ container: ModelContainer, id: UUID, kind: SourceKind) throws {
        let source = Source(kind: kind, displayName: "Test")
        source.id = id
        container.mainContext.insert(source)
        try container.mainContext.save()
    }

    private func needle(_ title: String) throws -> TrendingMatchRule.Needle {
        try #require(TrendingMatchRule.Needle(rawTitle: title))
    }

    private func movie(
        _ title: String, year: Int? = 2009, providerTMDBID: Int?
    ) throws -> TrendingCatalogMatcher.MovieEntry {
        TrendingCatalogMatcher.MovieEntry(
            needles: [try needle(title)], expectedYear: year, aliasYearFallback: nil, providerTMDBID: providerTMDBID
        )
    }

    private func streamIDs(_ resolution: TrendingResolution) -> Set<String> {
        switch resolution {
        case .movie(let snapshots), .xtreamSeries(let snapshots): Set(snapshots.map(\.streamID))
        case .m3uSeries(let snapshots): Set(snapshots.map(\.seriesKey))
        case .miss: []
        }
    }

    @Test func eineGleicheKennungTrifftOhneTitelUndOhneJahr() async throws {
        let container = try makeContainer()
        let sourceID = UUID()
        try insert(container, CachedChannel(streamID: "v1", name: "Ganz anderer Verleihtitel", kind: .vod, sourceID: sourceID, providerTMDBID: 19995))

        let matcher = TrendingCatalogMatcher.make(modelContainer: container)
        let result = try await matcher.resolveMovie(
            entry: try movie("Avatar", year: nil, providerTMDBID: 19995), sourceID: sourceID
        )

        #expect(streamIDs(result) == ["v1"])
    }

    @Test func dieKennungGehtVorDerTitelregel() async throws {
        let container = try makeContainer()
        let sourceID = UUID()
        try insert(container, CachedChannel(streamID: "mitID", name: "Fremdtitel", kind: .vod, sourceID: sourceID, providerTMDBID: 19995))
        try insert(container, CachedChannel(streamID: "nurTitel", name: "Avatar (2009)", kind: .vod, sourceID: sourceID, providerTMDBID: nil))
        try insert(container, CachedChannel(streamID: "andereID", name: "Avatar (2009) FHD", kind: .vod, sourceID: sourceID, providerTMDBID: 42))

        let matcher = TrendingCatalogMatcher.make(modelContainer: container)
        let result = try await matcher.resolveMovie(
            entry: try movie("Avatar", providerTMDBID: 19995), sourceID: sourceID
        )

        #expect(streamIDs(result) == ["mitID"], "nur die Zeile mit der Kennung, nicht die titelgleichen")
    }

    @Test func mehrereFassungenMitDerselbenKennungTreffenAlle() async throws {
        let container = try makeContainer()
        let sourceID = UUID()
        try insert(container, CachedChannel(streamID: "a", name: "Avatar 4K", kind: .vod, sourceID: sourceID, providerTMDBID: 7))
        try insert(container, CachedChannel(streamID: "b", name: "Avatar HD", kind: .vod, sourceID: sourceID, providerTMDBID: 7))

        let matcher = TrendingCatalogMatcher.make(modelContainer: container)
        let result = try await matcher.resolveMovie(entry: try movie("Avatar", providerTMDBID: 7), sourceID: sourceID)

        #expect(streamIDs(result) == ["a", "b"])
    }

    /// Kennt der Eintrag seine Nummer, darf der Titelrückfall nur Zeilen **ohne** Kennung
    /// treffen. Eine titel- und jahresgleiche Zeile mit einer *anderen* Nummer ist ein anderes Werk.
    @Test func eineWiderspruechlicheKennungIstNieEinTitelTreffer() async throws {
        let container = try makeContainer()
        let sourceID = UUID()
        try insert(container, CachedChannel(streamID: "a", name: "Avatar (2009)", kind: .vod, sourceID: sourceID, providerTMDBID: 42))

        let matcher = TrendingCatalogMatcher.make(modelContainer: container)
        let result = try await matcher.resolveMovie(entry: try movie("Avatar", providerTMDBID: 19995), sourceID: sourceID)

        #expect(result == .miss, "Zeile trägt Nummer 42, der Eintrag 19995: kein Treffer")
    }

    @Test func nebenEinerWiderspruechlichenZeileGewinntDieZeileOhneKennung() async throws {
        let container = try makeContainer()
        let sourceID = UUID()
        try insert(container, CachedChannel(streamID: "falsch", name: "Avatar (2009)", kind: .vod, sourceID: sourceID, providerTMDBID: 42))
        try insert(container, CachedChannel(streamID: "ohne", name: "Avatar (2009) FHD", kind: .vod, sourceID: sourceID, providerTMDBID: nil))
        try insert(container, CachedChannel(streamID: "null", name: "Avatar (2009) SD", kind: .vod, sourceID: sourceID, providerTMDBID: 0))

        let matcher = TrendingCatalogMatcher.make(modelContainer: container)
        let result = try await matcher.resolveMovie(entry: try movie("Avatar", providerTMDBID: 19995), sourceID: sourceID)

        #expect(streamIDs(result) == ["ohne", "null"], "Kennung 0 ist keine brauchbare Kennung")
    }

    @Test func eineXtreamSerieMitWiderspruechlicherKennungTrifftNicht() async throws {
        let container = try makeContainer()
        let sourceID = UUID()
        try insertSource(container, id: sourceID, kind: .xtream)
        try insert(container, CachedChannel(streamID: "falsch", name: "Dark", kind: .series, sourceID: sourceID, providerTMDBID: 42))
        let matcher = TrendingCatalogMatcher.make(modelContainer: container)
        let entry = TrendingCatalogMatcher.SeriesEntry(needles: [try needle("Dark")], providerTMDBID: 70523)

        #expect(try await matcher.resolveSeries(entry: entry, sourceID: sourceID) == .miss)

        try insert(container, CachedChannel(streamID: "ohne", name: "Dark FHD", kind: .series, sourceID: sourceID, providerTMDBID: nil))
        let result = try await matcher.resolveSeries(entry: entry, sourceID: sourceID)
        #expect(streamIDs(result) == ["ohne"], "die Zeile ohne Kennung gewinnt, die widersprechende nie")
    }

    @Test func einEintragOhneKennungVerhaeltSichWieBisher() async throws {
        let container = try makeContainer()
        let sourceID = UUID()
        try insert(container, CachedChannel(streamID: "a", name: "Avatar (2009)", kind: .vod, sourceID: sourceID, providerTMDBID: 19995))

        let matcher = TrendingCatalogMatcher.make(modelContainer: container)
        let result = try await matcher.resolveMovie(entry: try movie("Avatar", providerTMDBID: nil), sourceID: sourceID)

        #expect(streamIDs(result) == ["a"])
    }

    @Test func nullUndNegativeKennungenGeltenAlsKeineKennung() async throws {
        let container = try makeContainer()
        let sourceID = UUID()
        try insert(container, CachedChannel(streamID: "null", name: "Etwas", kind: .vod, sourceID: sourceID, providerTMDBID: 0))
        try insert(container, CachedChannel(streamID: "minus", name: "Anderes", kind: .vod, sourceID: sourceID, providerTMDBID: -1))

        let matcher = TrendingCatalogMatcher.make(modelContainer: container)
        let nullTreffer = try await matcher.resolveMovie(entry: try movie("Nichts", providerTMDBID: 0), sourceID: sourceID)
        let minusTreffer = try await matcher.resolveMovie(entry: try movie("Nichts", providerTMDBID: -1), sourceID: sourceID)

        #expect(nullTreffer == .miss)
        #expect(minusTreffer == .miss)
    }

    @Test func filmUndSerieTeilenKeinenNummernraum() async throws {
        let container = try makeContainer()
        let sourceID = UUID()
        try insertSource(container, id: sourceID, kind: .xtream)
        try insert(container, CachedChannel(streamID: "serie", name: "Etwas Serie", kind: .series, sourceID: sourceID, providerTMDBID: 603))

        let matcher = TrendingCatalogMatcher.make(modelContainer: container)
        let film = try await matcher.resolveMovie(entry: try movie("Matrix", providerTMDBID: 603), sourceID: sourceID)
        #expect(film == .miss, "eine Serie mit Nummer 603 ist kein Film 603")

        let serie = try await matcher.resolveSeries(
            entry: TrendingCatalogMatcher.SeriesEntry(needles: [try needle("Egal")], providerTMDBID: 603),
            sourceID: sourceID
        )
        #expect(streamIDs(serie) == ["serie"])
        guard case .xtreamSeries = serie else {
            Issue.record("Erwartete .xtreamSeries, bekam \(serie)")
            return
        }
    }

    @Test func ausgeblendeteGruppenUndPromoZeilenTreffenAuchMitKennungNicht() async throws {
        let container = try makeContainer()
        let sourceID = UUID()
        try insert(container, CachedChannel(
            streamID: "versteckt", name: "Avatar", groupTitle: "## Versteckt", kind: .vod, sourceID: sourceID,
            providerTMDBID: 7
        ))
        try insert(container, CachedChannel(streamID: "promo", name: "#### Avatar ####", kind: .vod, sourceID: sourceID, providerTMDBID: 7))

        let matcher = TrendingCatalogMatcher.make(modelContainer: container)
        let result = try await matcher.resolveMovie(entry: try movie("Avatar", providerTMDBID: 7), sourceID: sourceID)

        #expect(result == .miss)
    }

    @Test func einStapselTrifftJedenEintragEinzelnUndScanntEinmal() async throws {
        let container = try makeContainer()
        let sourceID = UUID()
        try insert(container, CachedChannel(streamID: "a", name: "Eins", kind: .vod, sourceID: sourceID, providerTMDBID: 1))
        try insert(container, CachedChannel(streamID: "b", name: "Zwei (2020)", kind: .vod, sourceID: sourceID, providerTMDBID: nil))

        let matcher = TrendingCatalogMatcher.make(modelContainer: container)
        let results = try await matcher.resolveMovies(
            entries: [
                try movie("Erster", providerTMDBID: 1),
                try movie("Zwei", year: 2020, providerTMDBID: 2),
                try movie("Drei", providerTMDBID: 3)
            ],
            sourceID: sourceID
        )

        #expect(results.map(streamIDs) == [["a"], ["b"], []])
        #expect(await matcher.scanCountForTesting == 1)
    }

    @Test func einM3UVerzeichnisKenntKeineKennungUndBleibtBeiDerTitelregel() async throws {
        let container = try makeContainer()
        let sourceID = UUID()
        try insertSource(container, id: sourceID, kind: .m3uURL)
        let context = container.mainContext
        context.insert(CachedSeries(sourceID: sourceID, groupTitle: nil, seriesKey: "dark", displayTitle: "Dark"))
        try context.save()

        let matcher = TrendingCatalogMatcher.make(modelContainer: container)
        let ueberKennung = try await matcher.resolveSeries(
            entry: TrendingCatalogMatcher.SeriesEntry(needles: [try needle("Anders")], providerTMDBID: 70523),
            sourceID: sourceID
        )
        let ueberTitel = try await matcher.resolveSeries(
            entry: TrendingCatalogMatcher.SeriesEntry(needles: [try needle("Dark")], providerTMDBID: 70523),
            sourceID: sourceID
        )

        #expect(ueberKennung == .miss)
        #expect(streamIDs(ueberTitel) == ["dark"])
    }
}
