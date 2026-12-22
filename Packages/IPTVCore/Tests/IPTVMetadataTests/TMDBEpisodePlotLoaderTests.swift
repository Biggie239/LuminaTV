import Foundation
import SwiftData
import Testing
import IPTVModels
@testable import IPTVMetadata

/// Der Lade-Ablauf der Folgentexte einer Staffel bei TMDB (B-902 PR 5c): Anfragezahlen je Sprache,
/// englischer Rückfall, 404 als Antwort, Teilausfall ohne Speichern, Abbruch.
///
/// Zähltests: „1 / 2" gilt für eine erfolgreiche **kalte** Staffel; „warm 0" setzt einen vollständig
/// gespeicherten Stand voraus.
@Suite struct TMDBEpisodePlotLoaderTests {
    private typealias Fixture = TMDBStoreFixture

    private let seasonPath = "/3/tv/1396/season/1"

    // MARK: - Bausteine

    private func episode(_ number: Int, name: String?, overview: String?) -> String {
        var fields = [#""episode_number":\#(number)"#, #""season_number":1"#]
        if let name { fields.append(#""name":"\#(name)""#) }
        if let overview { fields.append(#""overview":"\#(overview)""#) }
        fields.append(#""still_path":"/s\#(number).jpg""#)
        return "{" + fields.joined(separator: ",") + "}"
    }

    private func season(_ episodes: String...) -> String {
        #"{"season_number":1,"episodes":["# + episodes.joined(separator: ",") + "]}"
    }

    /// Antwortet je Sprache mit dem passenden Text.
    private func makeRouter(german: String, english: String) -> TMDBRoutedTransport {
        let router = TMDBRoutedTransport()
        router.route(seasonPath) { url in
            let body = url.tmdbQuery["language"] == MetadataContentLanguage.english.rawValue ? english : german
            return TMDBTransport.Response(statusCode: 200, data: Data(body.utf8))
        }
        return router
    }

    private func loader(
        _ router: TMDBRoutedTransport, store: TMDBTitleStore, language: MetadataContentLanguage = .german,
        hasAccess: Bool = true
    ) -> TMDBEpisodePlotLoader {
        TMDBEpisodePlotLoader(
            store: store, makeAccess: { hasAccess ? .test(router) : nil }, contentLanguage: language
        )
    }

    private var germanComplete: String {
        season(
            episode(1, name: "Pilot", overview: "Deutscher Text eins"),
            episode(2, name: "Zweite", overview: "Deutscher Text zwei")
        )
    }

    /// Deutsch mit Lücken: Folge 2 ohne Beschreibung, Folge 3 ohne Titel und Beschreibung.
    private var germanGaps: String {
        season(
            episode(1, name: "Pilot", overview: "Deutscher Text eins"),
            episode(2, name: "Zweite", overview: ""),
            episode(3, name: nil, overview: nil)
        )
    }

    private var english: String {
        season(
            episode(1, name: "Pilot EN", overview: "English one"),
            episode(2, name: "Second EN", overview: "English two"),
            episode(3, name: "Third EN", overview: "English three")
        )
    }

    // MARK: - Speicher zuerst

    /// Ein gespeicherter Stand braucht weder Zugang noch Anfrage.
    @Test func aStoredSeasonNeedsNeitherAccessNorRequest() async throws {
        let router = makeRouter(german: germanComplete, english: english)
        let (store, _) = try Fixture.makeStore()
        let stored = [SeasonEpisodePlot(seasonNumber: 1, episodeNumber: 1, title: "Gespeichert", plot: "Text")]
        try await store.storeEpisodePlots(stored, tmdbID: 1396, season: 1, contentLanguage: .german)

        let result = try await loader(router, store: store, hasAccess: false).plots(tmdbID: 1396, season: 1)

        #expect(result == stored)
        #expect(router.urls.isEmpty)
    }

    /// Ohne gespeicherten Stand und ohne Zugang gibt es nichts — kein Fehler, keine Anfrage.
    @Test func withoutAnyStoredSeasonAndWithoutAccessThereIsNothing() async throws {
        let router = makeRouter(german: germanComplete, english: english)
        let (store, _) = try Fixture.makeStore()

        let result = try await loader(router, store: store, hasAccess: false).plots(tmdbID: 1396, season: 1)

        #expect(result == nil)
        #expect(router.urls.isEmpty)
    }

    // MARK: - Anfragen

    /// Deutsch, alle Folgen vollständig: genau eine Anfrage, gespeichert, warm 0. Das Standbild kommt mit.
    @Test func aCompleteGermanSeasonCostsOneRequestAndIsStored() async throws {
        let router = makeRouter(german: germanComplete, english: english)
        let (store, _) = try Fixture.makeStore()
        let subject = loader(router, store: store)

        let cold = try #require(try await subject.plots(tmdbID: 1396, season: 1))
        let afterCold = router.urls.count
        let warm = try #require(try await subject.plots(tmdbID: 1396, season: 1))

        #expect(afterCold == 1)
        #expect(router.urls.count == afterCold, "Warm: keine Anfrage.")
        #expect(router.urls.first?.tmdbQuery["language"] == "de-DE")
        #expect(cold.map(\.title) == ["Pilot", "Zweite"])
        #expect(cold.first?.stillURL == "https://image.tmdb.org/t/p/w300/s1.jpg")
        #expect(cold.allSatisfy { $0.fallbackTitle == nil && $0.fallbackPlot == nil })
        #expect(warm == cold)
    }

    /// Deutsch mit Lücken: zwei Anfragen (deutsch, dann englisch); der englische Text steht **neben** dem
    /// deutschen, nur dort, wo der deutsche fehlt; gespeichert, warm 0.
    @Test func aGermanSeasonWithGapsCostsTwoRequestsAndKeepsTheEnglishFallbackBeside() async throws {
        let router = makeRouter(german: germanGaps, english: english)
        let (store, _) = try Fixture.makeStore()
        let subject = loader(router, store: store)

        let cold = try #require(try await subject.plots(tmdbID: 1396, season: 1))
        let afterCold = router.urls.count
        let warm = try #require(try await subject.plots(tmdbID: 1396, season: 1))

        #expect(afterCold == 2)
        #expect(router.urls.compactMap { $0.tmdbQuery["language"] } == ["de-DE", "en-US"])
        #expect(cold[0].title == "Pilot" && cold[0].fallbackTitle == nil && cold[0].fallbackPlot == nil,
                "Vollständige deutsche Folge: kein Rückfall daneben.")
        #expect(cold[1].plot == nil && cold[1].fallbackPlot == "English two" && cold[1].fallbackTitle == nil)
        #expect(cold[2].title == nil && cold[2].fallbackTitle == "Third EN" && cold[2].fallbackPlot == "English three")
        #expect(router.urls.count == afterCold, "Warm: der Stand samt Rückfall liegt im Speicher.")
        #expect(warm == cold)
    }

    /// Englisch: auch mit Lücken nie ein zweiter Abruf.
    @Test func anEnglishSeasonNeverCostsTwoRequests() async throws {
        let router = makeRouter(german: germanComplete, english: germanGaps)
        let (store, _) = try Fixture.makeStore()

        let result = try #require(try await loader(router, store: store, language: .english).plots(tmdbID: 1396, season: 1))

        #expect(router.urls.count == 1)
        #expect(router.urls.first?.tmdbQuery["language"] == "en-US")
        #expect(result.count == 3 && result.allSatisfy { $0.fallbackTitle == nil && $0.fallbackPlot == nil })
    }

    /// Die zwei Sprachen liegen getrennt im Speicher: Ein Sprachwechsel kostet einen Abruf, kein Mischstand.
    @Test func eachContentLanguageHasItsOwnStoredSeason() async throws {
        let router = makeRouter(german: germanComplete, english: english)
        let (store, _) = try Fixture.makeStore()
        _ = try await loader(router, store: store, language: .german).plots(tmdbID: 1396, season: 1)

        let englishResult = try #require(try await loader(router, store: store, language: .english).plots(tmdbID: 1396, season: 1))

        #expect(router.urls.count == 2)
        #expect(englishResult.map(\.title) == ["Pilot EN", "Second EN", "Third EN"])
    }

    // MARK: - Fehler und Antworten

    /// Scheitert nur der zweite Abruf, wird das deutsche Ergebnis gezeigt, aber **nicht gespeichert** — der
    /// nächste Besuch holt beides erneut.
    @Test func aFailingSecondFetchShowsTheGermanResultButStoresNothing() async throws {
        let router = TMDBRoutedTransport()
        let gaps = germanGaps
        router.route(seasonPath) { url in
            if url.tmdbQuery["language"] == "en-US" {
                return TMDBTransport.Response(statusCode: 500, data: Data())
            }
            return TMDBTransport.Response(statusCode: 200, data: Data(gaps.utf8))
        }
        let (store, container) = try Fixture.makeStore()
        let subject = loader(router, store: store)

        let shown = try #require(try await subject.plots(tmdbID: 1396, season: 1))

        #expect(shown.count == 3)
        #expect(shown.allSatisfy { $0.fallbackTitle == nil && $0.fallbackPlot == nil })
        #expect(try ModelContext(container).fetchCount(FetchDescriptor<CachedTMDBSeason>()) == 0, "Nichts gespeichert.")
        _ = try await subject.plots(tmdbID: 1396, season: 1)
        #expect(router.urls.count == 4, "Der nächste Besuch holt beide Sprachen erneut.")
    }

    /// 404 auf die Staffel ist eine Antwort, kein Fehler: leerer Stand, gespeichert, warm 0.
    @Test func aSeasonThatTMDBDoesNotKnowIsStoredAsAnEmptyState() async throws {
        let router = TMDBRoutedTransport()
        router.respond(seasonPath, status: 404, json: #"{"status_code":34,"success":false}"#)
        let (store, container) = try Fixture.makeStore()
        let subject = loader(router, store: store)

        let first = try await subject.plots(tmdbID: 1396, season: 1)
        let second = try await subject.plots(tmdbID: 1396, season: 1)

        #expect(first == [] && second == [])
        #expect(router.urls.count == 1, "Der leere Stand ist gespeichert; der zweite Besuch fragt nicht erneut.")
        #expect(try ModelContext(container).fetchCount(FetchDescriptor<CachedTMDBSeason>()) == 1)
    }

    /// Netz-, Server- und Drosselfehler sind keine Antwort: `nil`, nichts gespeichert.
    @Test(arguments: [500, 429, 401])
    func otherFailuresYieldNothingAndStoreNothing(status: Int) async throws {
        let router = TMDBRoutedTransport()
        router.respond(seasonPath, status: status, json: "{}")
        let (store, container) = try Fixture.makeStore()

        let result = try await loader(router, store: store).plots(tmdbID: 1396, season: 1)

        #expect(result == nil)
        #expect(try ModelContext(container).fetchCount(FetchDescriptor<CachedTMDBSeason>()) == 0)
    }

    /// Ein Abbruch bleibt ein Abbruch — er wird weder zu `nil` noch zu einem gespeicherten Stand.
    @Test func cancellationStaysCancellation() async throws {
        let router = makeRouter(german: germanComplete, english: english)
        let (store, container) = try Fixture.makeStore()
        let subject = loader(router, store: store)

        let task = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return try await subject.plots(tmdbID: 1396, season: 1)
        }

        await #expect(throws: CancellationError.self) { _ = try await task.value }
        #expect(try ModelContext(container).fetchCount(FetchDescriptor<CachedTMDBSeason>()) == 0)
    }
}
