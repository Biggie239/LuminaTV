import Foundation
import SwiftData
import Testing
import IPTVMetadata
import IPTVModels
import IPTVSync
@testable import IPTVPlayer_iOS

/// **B-902 PR 6 — die Trend-Reihen aus den TMDB-Wochenlisten, Abgleich und Sperrprüfung.**
///
/// Die Karten einer Reihe entstehen aus dem Abgleich des Stores (`memoizedMatches`) und dem Nachweis
/// unter dem heutigen Sperrstand (`TrendingResolution.proven`, in der Startseite `provenMatches`). Hier
/// läuft genau diese Kette gegen einen echten Katalog: Der Treffer entsteht über die **Anbieter-Kennung**
/// (der Katalogname weicht vom Titel der Liste ab), und ein gesperrter Titel mit **richtiger** TMDB-Nummer
/// erscheint weder frisch abgeglichen noch über einen bereits **gespeicherten** Treffer.
@Suite @MainActor struct TrendingRailLockHostedTests {
    private typealias Fixture = TrendingRailHostedFixture

    private let locked = ContentLockSnapshot.enforced(ContentLockList()!)

    private func eintrag(_ id: Int, _ titel: String) -> TrendingEntry {
        TrendingEntry(
            id: id, title: titel, originalTitle: nil, posterPath: "https://image.tmdb.org/t/p/w500/p\(id).jpg",
            backdropPath: nil, plot: nil, year: 2026, rating: nil
        )
    }

    private func liste() -> TrendingWeekSnapshot {
        TrendingWeekSnapshot(
            fetchedAt: Date(timeIntervalSince1970: Date().timeIntervalSince1970.rounded(.down)),
            contentLanguage: MetadataContentLanguage.german.rawValue,
            movies: [eintrag(11, "Trendfilm Elf"), eintrag(22, "Trendfilm Zweiundzwanzig"), eintrag(33, "Ohne Treffer")],
            series: [eintrag(8, "Trendserie")]
        )
    }

    /// Eine Quelle, in der Film 11 harmlos in „Kino" und Film 22 in der erkannten Erwachsenen-Kategorie
    /// „Privat" liegt. Beide tragen nur die **Kennung** — die Katalognamen gleichen den Listentiteln nicht.
    private func seedKatalog(_ container: ModelContainer) throws -> Fixture.Katalog {
        let katalog = try Fixture.seed(container)
        let context = container.mainContext
        context.insert(CachedChannelGroup(
            sourceID: katalog.sourceID, kind: .vod, groupTitle: "Kino", channelCount: 5, generation: katalog.vod
        ))
        context.insert(CachedChannelGroup(
            sourceID: katalog.sourceID, kind: .vod, groupTitle: "Privat", channelCount: 5,
            generation: katalog.vod, adultChannelCount: 5
        ))
        context.insert(CachedChannel(
            streamID: "ok", name: "DE| Verleihtitel Eins", groupTitle: "Kino", kind: .vod,
            sourceID: katalog.sourceID, providerTMDBID: 11, generation: katalog.vod
        ))
        context.insert(CachedChannel(
            streamID: "gesperrt", name: "DE| Verleihtitel Zwei", groupTitle: "Privat", kind: .vod,
            sourceID: katalog.sourceID, providerTMDBID: 22, generation: katalog.vod
        ))
        try context.save()
        return katalog
    }

    private func streamIDs(_ resolution: TrendingResolution) -> [String] {
        if case .movie(let snapshots) = resolution { return snapshots.map(\.streamID) }
        return []
    }

    // MARK: - Die Reihe zeigt die abgeglichenen Titel

    @Test func theRailMatchesTheListTitlesThroughTheProviderIDAndSkipsTitlesWithoutAHit() async throws {
        let aufbau = try Fixture.aufbau()
        defer { try? FileManager.default.removeItem(at: aufbau.directory) }
        let katalog = try seedKatalog(aufbau.container)
        let liste = liste()
        try await aufbau.fileStore.write(liste)
        _ = await aufbau.store.cachedList()

        await aufbau.store.warmResolutions(sourceID: katalog.sourceID, catalogGeneration: 0)

        let filme = try #require(aufbau.store.memoizedMatches(
            in: liste, mediaType: .movie, sourceID: katalog.sourceID, catalogGeneration: 0
        ))
        #expect(filme.map(\.entry.id) == [11, 22], "in Rangfolge der Liste; Titel 33 hat keinen Treffer")
        #expect(filme.map { streamIDs($0.resolution) } == [["ok"], ["gesperrt"]])
        let serien = try #require(aufbau.store.memoizedMatches(
            in: liste, mediaType: .tv, sourceID: katalog.sourceID, catalogGeneration: 0
        ))
        #expect(serien.isEmpty, "keine Serie im Katalog: ein Ergebnis, aber ohne Treffer")
    }

    // MARK: - Sperrprüfung

    /// Der Abgleich (Memo) ist sperrfrei; der Nachweis unter dem heutigen Sperrstand nimmt den Titel der
    /// erkannten Erwachsenen-Kategorie heraus — **auch wenn seine TMDB-Nummer stimmt**.
    @Test func aLockedTitleWithTheRightTMDBIDIsNotShownUnderAnEnforcingLock() async throws {
        let aufbau = try Fixture.aufbau()
        defer { try? FileManager.default.removeItem(at: aufbau.directory) }
        let katalog = try seedKatalog(aufbau.container)
        let liste = liste()
        try await aufbau.fileStore.write(liste)
        _ = await aufbau.store.cachedList()
        await aufbau.store.warmResolutions(sourceID: katalog.sourceID, catalogGeneration: 0)
        let treffer = try #require(aufbau.store.memoizedMatches(
            in: liste, mediaType: .movie, sourceID: katalog.sourceID, catalogGeneration: 0
        ))

        let gesperrt = try TrendingResolution.proven(
            treffer.map(\.resolution), in: aufbau.container.mainContext, sourceID: katalog.sourceID, locks: locked
        )
        let offen = try TrendingResolution.proven(
            treffer.map(\.resolution), in: aufbau.container.mainContext, sourceID: katalog.sourceID, locks: .unlocked
        )

        #expect(gesperrt.map(streamIDs) == [["ok"], []], "der gesperrte Titel fehlt, der harmlose bleibt")
        #expect(offen.map(streamIDs) == [["ok"], ["gesperrt"]], "Gegenprobe: ohne Sperre beide")
    }

    /// Auch ein bereits **gespeicherter** Treffer (Abgleich-Datei, nach dem Neustart wiederhergestellt) trägt
    /// den gesperrten Titel nicht an der Sperre vorbei: Der Nachweis läuft bei jeder Anzeige neu.
    @Test func aLockedTitleIsNotShownThroughAStoredMatchEither() async throws {
        let erster = try Fixture.aufbau()
        defer { try? FileManager.default.removeItem(at: erster.directory) }
        let katalog = try seedKatalog(erster.container)
        let liste = liste()
        try await erster.fileStore.write(liste)
        _ = await erster.store.cachedList()
        await erster.store.warmResolutions(sourceID: katalog.sourceID, catalogGeneration: 0)
        #expect(await erster.matchStore.stored(sourceID: katalog.sourceID) != nil, "Voraussetzung: Abgleich gespeichert")

        // „Neustart": neuer Speicher, dieselben Dateien und derselbe Katalog; der Scan darf nicht laufen.
        let scans = Fixture.Zaehler()
        let zweiter = try Fixture.aufbau(
            seams: Fixture.zaehlenderScan(scans, ergebnis: Fixture.Matches()),
            container: erster.container, directory: erster.directory
        )
        _ = await zweiter.store.cachedList()
        await zweiter.store.warmResolutions(sourceID: katalog.sourceID, catalogGeneration: 0)
        #expect(scans.stand == 0, "aus der Datei wiederhergestellt, kein Scan")
        let treffer = try #require(zweiter.store.memoizedMatches(
            in: liste, mediaType: .movie, sourceID: katalog.sourceID, catalogGeneration: 0
        ))
        #expect(treffer.map(\.entry.id) == [11, 22], "der gespeicherte Abgleich trägt beide")

        let gesperrt = try TrendingResolution.proven(
            treffer.map(\.resolution), in: zweiter.container.mainContext, sourceID: katalog.sourceID, locks: locked
        )

        let alles = try TrendingResolution.proven(
            treffer.map(\.resolution), in: zweiter.container.mainContext, sourceID: katalog.sourceID,
            locks: .lockEverything
        )

        #expect(gesperrt.map(streamIDs) == [["ok"], []])
        #expect(alles == [.miss, .miss], "„alles gesperrt“: gar nichts")
    }
}

// MARK: - Trend-Topf des Katalog-Kopfs (B-902 PR 6)

/// Eine Trend-Quelle mit festem Stand und festem Abgleich — der Kopf liest sie wie den Speicher der Reihen.
@MainActor
private final class FesteTrendQuelle: CatalogHeroTrendSource {
    let list: TrendingWeekSnapshot
    let matches: [CatalogHeroTrendMatch]

    init(list: TrendingWeekSnapshot, matches: [CatalogHeroTrendMatch]) {
        self.list = list
        self.matches = matches
    }

    func cachedList() async -> TrendingWeekSnapshot? { list }

    func resolvedEntries(
        matching list: TrendingWeekSnapshot, mediaType: TitleMediaType, sourceID: UUID, catalogGeneration: Int
    ) async -> [CatalogHeroTrendMatch]? { matches }
}

/// Der Kopf über den Kategorien nimmt den Trend-Topf aus der TMDB-Wochenliste — ohne TheTVDB-Tor
/// (`hasAPIKey` bleibt aus) — und zeigt unter greifender Sperre keinen Trend-Titel.
@Suite("CatalogHeroStore · Trend-Topf aus TMDB") @MainActor struct CatalogHeroTrendPotHostedTests {
    private let bed = HeroStoreBed()

    private func aufbau(kennung: Int? = 11, hasTMDBKey: Bool = true) throws -> (store: CatalogHeroStore, sourceID: UUID) {
        let container = try bed.makeContainer()
        let sourceID = UUID()
        try bed.insertSource(container, id: sourceID)
        let kanal = try bed.insertMovie(
            container, streamID: "a", name: "Verleihtitel A", sourceID: sourceID,
            logoURL: "https://anbieter.test/a.jpg"
        )
        kanal.providerTMDBID = kennung
        try container.mainContext.save()
        let eintrag = TrendingEntry(
            id: 11, title: "Trendtitel", originalTitle: nil, posterPath: "https://image.tmdb.org/t/p/w500/t.jpg",
            backdropPath: nil, plot: "Handlung der Liste", year: 2026, rating: "7.5"
        )
        let liste = TrendingWeekSnapshot(
            fetchedAt: Date(timeIntervalSince1970: 1_700_000_000), contentLanguage: "de-DE",
            movies: [eintrag], series: []
        )
        let quelle = FesteTrendQuelle(
            list: liste,
            matches: [CatalogHeroTrendMatch(entry: eintrag, resolution: .movie([CachedChannelSnapshot(copying: kanal)]))]
        )
        return (bed.makeStore(container, hasTMDBKey: hasTMDBKey, trending: quelle), sourceID)
    }

    @Test func theTrendPotTakesTheListTitlePosterAndFieldsWithoutAnyTheTVDBGate() async throws {
        let (store, sourceID) = try aufbau()

        let slides = await store.slides(sourceID: sourceID, kind: .vod, hiddenGroupKeys: [])

        let slide = try #require(slides.first)
        #expect(slides.count == 1, "derselbe Katalogtitel steht nicht zweimal da")
        #expect(slide.title == "Trendtitel", "der Listentitel in der Inhaltssprache")
        #expect(slide.posterURL == "https://image.tmdb.org/t/p/w500/t.jpg")
        #expect(slide.overview == "Handlung der Liste")
        #expect(slide.ratingText == "7.5")
        #expect(slide.yearText == "2026")
    }

    /// B-975: Ohne belegte Zuordnung zeigt die Detailseite den Katalognamen — der Trend-Platz auch.
    @Test func aTrendSlideWithoutAProvenMatchShowsTheCatalogTitle() async throws {
        let (store, sourceID) = try aufbau(kennung: nil)

        let slide = try #require(await store.slides(sourceID: sourceID, kind: .vod, hiddenGroupKeys: []).first)

        #expect(slide.title == "Verleihtitel A")
        #expect(slide.posterURL == "https://image.tmdb.org/t/p/w500/t.jpg", "Plakat und Auswahl bleiben beim Trend.")
    }

    /// Ohne TMDB-Schlüssel kann die Detailseite das Werk nicht auflösen und zeigt den Katalognamen.
    @Test func aTrendSlideWithoutATMDBKeyShowsTheCatalogTitle() async throws {
        let (store, sourceID) = try aufbau(hasTMDBKey: false)

        let slide = try #require(await store.slides(sourceID: sourceID, kind: .vod, hiddenGroupKeys: []).first)

        #expect(slide.title == "Verleihtitel A")
    }

    @Test func underAnEnforcingLockTheHeaderShowsNoTrendTitle() async throws {
        let (store, sourceID) = try aufbau()

        let slides = await store.slides(
            sourceID: sourceID, kind: .vod, hiddenGroupKeys: [], locks: .enforced(ContentLockList()!)
        )

        #expect(slides.map(\.title) == ["Verleihtitel A"], "der Katalogtitel bleibt, der Trend-Topf fehlt")
        #expect(slides.first?.posterURL != "https://image.tmdb.org/t/p/w500/t.jpg")
    }

    // MARK: - Keine fremde Wertung

    /// Katalogfilm „The Matrix" (Anbieterwertung 6.1, Kennung 603) mit gespeicherter TMDB-Zeile 603
    /// (7.4 bei 500 Stimmen, Genre) und einem Trend-Eintrag **ohne Wertung** mit der Nummer `trendID`.
    /// `sicher: false`: ohne Kennung und mit fremdem Treffertitel, die Zuordnung ist nicht vertrauenswürdig.
    private func wertungsAufbau(trendID: Int, sicher: Bool = true) async throws -> (store: CatalogHeroStore, sourceID: UUID) {
        let container = try bed.makeContainer()
        let sourceID = UUID()
        try bed.insertSource(container, id: sourceID)
        let kanal = try bed.insertMovie(
            container, streamID: "matrix", name: "The Matrix", sourceID: sourceID, logoURL: "https://anbieter.test/m.jpg"
        )
        kanal.providerTMDBID = sicher ? 603 : nil
        kanal.providerRating = "6.1"
        try container.mainContext.save()
        let schluessel = try #require(EnrichmentIdentity(title: "The Matrix", mediaType: .movie)).searchKey
        try await TMDBTitleStore.make(modelContainer: container).store(
            TMDBTitleDetails(
                tmdbID: 603, mediaType: .movie, posterURL: "https://image.tmdb.org/t/p/w500/tmdb.jpg",
                plotDeu: "Cache-Text", plotEng: "Cache-Text", genre: "Science-Fiction", year: 1999,
                rating: "7.4", voteCount: 500, matchedTitle: sicher ? "The Matrix" : "Ganz anderer Film", hasFullDetails: true
            ),
            searchKey: schluessel
        )
        let eintrag = TrendingEntry(
            id: trendID, title: "Trend Matrix", originalTitle: nil,
            posterPath: "https://image.tmdb.org/t/p/w500/trend.jpg", backdropPath: nil, plot: nil, year: nil, rating: nil
        )
        let liste = TrendingWeekSnapshot(
            fetchedAt: Date(timeIntervalSince1970: 1_700_000_000), contentLanguage: "de-DE", movies: [eintrag], series: []
        )
        let quelle = FesteTrendQuelle(
            list: liste,
            matches: [CatalogHeroTrendMatch(entry: eintrag, resolution: .movie([CachedChannelSnapshot(copying: kanal)]))]
        )
        return (bed.makeStore(container, trending: quelle), sourceID)
    }

    /// B-972: Löst die Detailseite ein anderes Werk auf, folgt ihr der ganze Platz, nicht nur der Titel.
    @Test func aTrendSlideNeverMixesTwoWorks() async throws {
        let (store, sourceID) = try await wertungsAufbau(trendID: 999)

        let slide = try #require(await store.slides(sourceID: sourceID, kind: .vod, hiddenGroupKeys: []).first)

        #expect(slide.workID == 603)
        #expect(slide.title == "The Matrix", "B-975: der Titel der Detailseite, also der Zeile des Ziels")
        #expect(slide.posterURL == "https://image.tmdb.org/t/p/w500/tmdb.jpg", "nicht das Plakat des Trendeintrags")
        #expect(slide.ratingText == "7.4")
        #expect(slide.genreText == "Science-Fiction")
        #expect(slide.overview == "Cache-Text")
    }

    @Test func aTrendSlideTakesNothingFromAnUncertainMatch() async throws {
        let (store, sourceID) = try await wertungsAufbau(trendID: 999, sicher: false)

        let slide = try #require(await store.slides(sourceID: sourceID, kind: .vod, hiddenGroupKeys: []).first)

        #expect(slide.workID == 999)
        #expect(slide.posterURL == "https://image.tmdb.org/t/p/w500/trend.jpg")
        #expect(slide.ratingText == nil, "weder Cache-Wertung 7.4 (Nummer 603) noch Anbieterwertung 6.1")
        #expect(slide.genreText == nil)
        #expect(slide.overview == nil)
    }

    @Test func aTrendSlideMayTakeTheRatingAndFieldsOfTheSameWork() async throws {
        let (store, sourceID) = try await wertungsAufbau(trendID: 603)

        let slide = try #require(await store.slides(sourceID: sourceID, kind: .vod, hiddenGroupKeys: []).first)

        #expect(slide.title == "The Matrix", "B-975: der Titel der Detailseite, also der Zeile des Ziels")
        #expect(slide.ratingText == "7.4", "dieselbe Nummer: die Cache-Wertung (ab 20 Stimmen) füllt die Lücke")
        #expect(slide.genreText == "Science-Fiction")
        #expect(slide.overview == "Cache-Text")
    }
}
