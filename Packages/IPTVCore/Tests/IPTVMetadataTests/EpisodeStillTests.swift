import Foundation
import SwiftData
import Testing
import IPTVModels
@testable import IPTVMetadata

/// Folgenbilder aus TMDB (B-902 PR 5b, F14): Das Standbild kommt aus dem **vorhandenen** Staffelabruf (kein
/// zusätzlicher API-Aufruf), liegt in der versionierten Nutzlast, wird nach Güte gegen das Anbieterbild gewählt und
/// ist nur aus dem Speicher lesbar.
@Suite struct EpisodeStillTests {
    private typealias Fixture = TMDBStoreFixture
    private let seasonPath = "/3/tv/1396/season/1"
    private let still1 = "https://image.tmdb.org/t/p/w300/s1.jpg"

    private func seasonBody(withStills: Bool) -> String {
        func episode(_ number: Int) -> String {
            let still = withStills ? #","still_path":"/s\#(number).jpg""# : ""
            return #"{"episode_number":\#(number),"season_number":1,"name":"Folge \#(number)","overview":"Text \#(number)"\#(still)}"#
        }
        return #"{"season_number":1,"episodes":["# + episode(1) + "," + episode(2) + "]}"
    }

    private func router(withStills: Bool = true) -> TMDBRoutedTransport {
        let router = TMDBRoutedTransport()
        router.respond(seasonPath, json: seasonBody(withStills: withStills))
        return router
    }

    private func loader(_ router: TMDBRoutedTransport, store: TMDBTitleStore) -> TMDBEpisodePlotLoader {
        TMDBEpisodePlotLoader(store: store, makeAccess: { .test(router) }, contentLanguage: .german)
    }

    // MARK: - Aus dem vorhandenen Abruf, gespeichert

    /// Das Standbild kommt aus **demselben** Staffelabruf: eine Anfrage je Staffel wie bisher; warm 0 — und gespeichert.
    @Test func theStillComesFromTheExistingSeasonRequestAndIsStored() async throws {
        let router = router()
        let (store, _) = try Fixture.makeStore()
        let subject = loader(router, store: store)

        let cold = try #require(try await subject.plots(tmdbID: 1396, season: 1))
        let warm = try #require(try await subject.plots(tmdbID: 1396, season: 1))

        #expect(router.urls.count == 1, "Weiterhin eine Anfrage je Staffel; das Bild kostet nichts extra.")
        #expect(cold.first?.stillURL == still1 && warm.first?.stillURL == still1)
        let index = EpisodePlotIndex(warm, season: 1)
        #expect(index.still(forEpisode: 1, inSeason: 1) == still1)
        #expect(index.still(forEpisode: 1, inSeason: 2) == nil, "Andere Staffel: nie das Bild einer anderen Folge.")
        #expect(index.still(forEpisode: nil, inSeason: 1) == nil)
        #expect(!EpisodePlotIndex([SeasonEpisodePlot(seasonNumber: 1, episodeNumber: 1, plot: nil, stillURL: still1)], season: 1).isEmpty)
    }

    // MARK: - Versionierte Nutzlast

    /// Migration: Eine Zeile der alten Nutzlastversion (1) gilt als abgelaufen und wird beim **nächsten normalen
    /// Staffelabruf** erneuert — kein zusätzlicher Abruf: Es ist derselbe eine Abruf, den ein abgelaufener Stand ohnehin
    /// braucht. Danach trägt die Zeile Version 2 samt Bildern, und warm kostet nichts.
    @Test @MainActor func aVersionOneRowWithoutStillsIsRefilledByTheNextNormalSeasonFetch() async throws {
        let router = router()
        let (store, container) = try Fixture.makeStore()
        let context = ModelContext(container)
        let oldPayload = Data(#"[{"episodeNumber":1,"title":"Folge 1","plot":"Text 1"}]"#.utf8)
        context.insert(CachedTMDBSeason(
            tmdbID: 1396, seasonNumber: 1, payload: oldPayload, contentLanguageRawValue: "de-DE", payloadVersion: 1
        ))
        try context.save()
        #expect(CachedTMDBSeason.currentPayloadVersion == 2)
        #expect(try await store.cachedEpisodePlots(tmdbID: 1396, season: 1, contentLanguage: .german) == nil,
                "Version 1 gilt als abgelaufen.")

        let refilled = try #require(try await loader(router, store: store).plots(tmdbID: 1396, season: 1))
        let again = try #require(try await loader(router, store: store).plots(tmdbID: 1396, season: 1))

        #expect(router.urls.count == 1, "Genau der eine normale Staffelabruf, danach 0.")
        #expect(refilled.first?.stillURL == still1 && again == refilled)
        let row = try #require(try ModelContext(container).fetch(FetchDescriptor<CachedTMDBSeason>()).first)
        #expect(row.payloadVersion == 2)
    }

    /// Eine Folge ohne `still_path` bleibt ohne Bild — das ist ein gültiger Stand, kein Grund zum Neuabruf.
    @Test func anEpisodeWithoutAStillPathIsAValidStateAndCausesNoRefetch() async throws {
        let router = router(withStills: false)
        let (store, _) = try Fixture.makeStore()
        let subject = loader(router, store: store)

        let first = try #require(try await subject.plots(tmdbID: 1396, season: 1))
        _ = try await subject.plots(tmdbID: 1396, season: 1)

        #expect(first.allSatisfy { $0.stillURL == nil })
        #expect(router.urls.count == 1)
    }

    // MARK: - Nur aus dem Speicher

    @Test func theFacadeReadsAStoredStillWithoutAccessOrNetwork() async throws {
        let (store, _) = try Fixture.makeStore()
        try await store.storeEpisodePlots(
            [SeasonEpisodePlot(seasonNumber: 1, episodeNumber: 2, title: "Zwei", plot: nil, stillURL: still1)],
            tmdbID: 1396, season: 1, contentLanguage: .german
        )

        let hit = await TMDBEnrichment.cachedEpisodeStill(
            tmdbID: 1396, season: 1, episode: 2, store: store, language: .german
        )
        let wrongEpisode = await TMDBEnrichment.cachedEpisodeStill(
            tmdbID: 1396, season: 1, episode: 1, store: store, language: .german
        )
        let otherWork = await TMDBEnrichment.cachedEpisodeStill(
            tmdbID: 4711, season: 1, episode: 2, store: store, language: .german
        )
        let otherLanguage = await TMDBEnrichment.cachedEpisodeStill(
            tmdbID: 1396, season: 1, episode: 2, store: store, language: .english
        )

        #expect(hit == still1)
        #expect(wrongEpisode == nil && otherWork == nil && otherLanguage == nil)
    }

    // MARK: - Wahl nach Güte

    private let provider = "https://provider.example/folge.jpg"

    @Test func aTrustedMatchPutsTheStillBeforeTheProviderImage() {
        #expect(EpisodeImageChoice.candidates(tmdbStill: still1, providerImage: provider, quality: .trusted) == [still1, provider])
    }

    @Test func aWeakMatchPutsTheProviderImageFirstAndTMDBFillsTheGap() {
        #expect(EpisodeImageChoice.candidates(tmdbStill: still1, providerImage: provider, quality: .weak) == [provider, still1])
        #expect(EpisodeImageChoice.candidates(tmdbStill: still1, providerImage: nil, quality: .weak) == [still1])
        #expect(EpisodeImageChoice.candidates(tmdbStill: still1, providerImage: "  ", quality: .weak) == [still1])
    }

    @Test func withoutAMatchOnlyTheProviderImageCounts() {
        #expect(EpisodeImageChoice.candidates(tmdbStill: still1, providerImage: provider, quality: nil) == [provider])
        #expect(EpisodeImageChoice.candidates(tmdbStill: nil, providerImage: nil, quality: .trusted).isEmpty)
        #expect(EpisodeImageChoice.candidates(tmdbStill: provider, providerImage: provider, quality: .trusted) == [provider])
    }

    @Test func aDeadAddressFallsBackToTheNextCandidate() {
        let trusted = EpisodeImageChoice.candidates(tmdbStill: still1, providerImage: provider, quality: .trusted)
        let weak = EpisodeImageChoice.candidates(tmdbStill: still1, providerImage: provider, quality: .weak)

        #expect(EpisodeImageChoice.firstAvailable(trusted, isUnavailable: { $0 == self.still1 }) == provider)
        #expect(EpisodeImageChoice.firstAvailable(weak, isUnavailable: { $0 == self.provider }) == still1)
        #expect(EpisodeImageChoice.firstAvailable(weak, isUnavailable: { _ in true }) == nil)
    }
}
