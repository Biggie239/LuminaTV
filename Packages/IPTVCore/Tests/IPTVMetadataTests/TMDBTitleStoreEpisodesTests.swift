import Foundation
import SwiftData
import Testing
import IPTVModels
@testable import IPTVMetadata

/// Folgen je Staffel im TMDB-Cache (B-902): je Sprache getrennt, mit Standbild, 30 Tage, nur Erfolge.
@Suite struct TMDBTitleStoreEpisodesTests {
    private typealias Fixture = TMDBStoreFixture
    private let day: TimeInterval = 24 * 60 * 60

    private func plot(
        _ number: Int, season: Int = 1, title: String? = nil, plot: String? = nil, still: String? = nil,
        fallbackTitle: String? = nil, fallbackPlot: String? = nil
    ) -> SeasonEpisodePlot {
        SeasonEpisodePlot(
            seasonNumber: season, episodeNumber: number, title: title, plot: plot,
            fallbackTitle: fallbackTitle, fallbackPlot: fallbackPlot, stillURL: still
        )
    }

    private func seasonRowCount(_ container: ModelContainer) throws -> Int {
        try ModelContext(container).fetchCount(FetchDescriptor<CachedTMDBSeason>())
    }

    @Test func storedEpisodesComeBackWithTheirStillImage() async throws {
        let (store, _) = try Fixture.makeStore()
        let still = "https://image.tmdb.org/t/p/w300/s.jpg"
        try await store.storeEpisodePlots([
            plot(1, title: "Pilot", plot: "Eins", still: still),
            plot(2, title: "Zwei")
        ], tmdbID: 1396, season: 1, contentLanguage: .german)

        let cached = try #require(try await store.cachedEpisodePlots(tmdbID: 1396, season: 1, contentLanguage: .german))

        #expect(cached.map(\.episodeNumber) == [1, 2])
        #expect(cached[0] == plot(1, title: "Pilot", plot: "Eins", still: still))
        #expect(cached[1].stillURL == nil)
        #expect(cached.allSatisfy { $0.seasonNumber == 1 })
    }

    @Test func theEnglishFallbackFieldsAreKept() async throws {
        let (store, _) = try Fixture.makeStore()
        try await store.storeEpisodePlots([
            plot(1, title: nil, plot: nil, fallbackTitle: "Pilot", fallbackPlot: "English")
        ], tmdbID: 1396, season: 1, contentLanguage: .german)

        let cached = try #require(try await store.cachedEpisodePlots(tmdbID: 1396, season: 1, contentLanguage: .german))
        #expect(cached.first?.fallbackTitle == "Pilot")
        #expect(cached.first?.fallbackPlot == "English")
    }

    /// Eine Staffel ohne verwertbare Folgen legt trotzdem eine Zeile an: Der Abruf hat stattgefunden.
    @Test func anEmptySeasonStillCreatesARow() async throws {
        let (store, container) = try Fixture.makeStore()
        #expect(try await store.cachedEpisodePlots(tmdbID: 1396, season: 1, contentLanguage: .german) == nil)

        try await store.storeEpisodePlots([], tmdbID: 1396, season: 1, contentLanguage: .german)

        #expect(try await store.cachedEpisodePlots(tmdbID: 1396, season: 1, contentLanguage: .german) == [])
        #expect(try seasonRowCount(container) == 1)
    }

    @Test func anEpisodeWithNothingToShowIsDroppedButAStillAloneIsKept() async throws {
        let (store, _) = try Fixture.makeStore()
        try await store.storeEpisodePlots([
            plot(1), plot(2, title: "", plot: ""), plot(3, still: "https://image.tmdb.org/t/p/w300/x.jpg")
        ], tmdbID: 1396, season: 1, contentLanguage: .german)

        let cached = try await store.cachedEpisodePlots(tmdbID: 1396, season: 1, contentLanguage: .german)
        #expect(cached?.map(\.episodeNumber) == [3])
    }

    @Test func plotsOfAnotherSeasonAreNotWrittenIntoThisOne() async throws {
        let (store, _) = try Fixture.makeStore()
        try await store.storeEpisodePlots([
            plot(1, title: "Eins"), plot(1, season: 2, title: "Fremd")
        ], tmdbID: 1396, season: 1, contentLanguage: .german)

        let cached = try await store.cachedEpisodePlots(tmdbID: 1396, season: 1, contentLanguage: .german)
        #expect(cached?.map(\.title) == ["Eins"])
    }

    @Test func aNewFetchReplacesTheOldStateCompletely() async throws {
        let (store, container) = try Fixture.makeStore()
        try await store.storeEpisodePlots([
            plot(1, title: "Alt"), plot(2, title: "Zurückgezogen")
        ], tmdbID: 1396, season: 1, contentLanguage: .german)
        try await store.storeEpisodePlots([plot(1, title: "Neu")], tmdbID: 1396, season: 1, contentLanguage: .german)

        let cached = try await store.cachedEpisodePlots(tmdbID: 1396, season: 1, contentLanguage: .german)
        #expect(cached?.map(\.title) == ["Neu"])
        #expect(try seasonRowCount(container) == 1)
    }

    @Test func contentLanguagesAreKeptApart() async throws {
        let (store, container) = try Fixture.makeStore()
        try await store.storeEpisodePlots([plot(1, title: "Deutsch")], tmdbID: 1396, season: 1, contentLanguage: .german)
        #expect(try await store.cachedEpisodePlots(tmdbID: 1396, season: 1, contentLanguage: .english) == nil)

        try await store.storeEpisodePlots([plot(1, title: "English")], tmdbID: 1396, season: 1, contentLanguage: .english)
        #expect(try await store.cachedEpisodePlots(tmdbID: 1396, season: 1, contentLanguage: .german)?.first?.title == "Deutsch")
        #expect(try await store.cachedEpisodePlots(tmdbID: 1396, season: 1, contentLanguage: .english)?.first?.title == "English")
        #expect(try seasonRowCount(container) == 2)
    }

    @Test func seasonsAndSeriesAreKeptApart() async throws {
        let (store, _) = try Fixture.makeStore()
        try await store.storeEpisodePlots([plot(1, title: "S1")], tmdbID: 1396, season: 1, contentLanguage: .german)
        try await store.storeEpisodePlots([plot(1, season: 2, title: "S2")], tmdbID: 1396, season: 2, contentLanguage: .german)
        try await store.storeEpisodePlots([plot(1, title: "Andere Serie")], tmdbID: 7, season: 1, contentLanguage: .german)

        #expect(try await store.cachedEpisodePlots(tmdbID: 1396, season: 1, contentLanguage: .german)?.first?.title == "S1")
        #expect(try await store.cachedEpisodePlots(tmdbID: 1396, season: 2, contentLanguage: .german)?.first?.title == "S2")
        #expect(try await store.cachedEpisodePlots(tmdbID: 7, season: 1, contentLanguage: .german)?.first?.title == "Andere Serie")
        #expect(try await store.cachedEpisodePlots(tmdbID: 1396, season: 3, contentLanguage: .german) == nil)
    }

    @Test func theyExpireAfterThirtyDays() async throws {
        let (store, _) = try Fixture.makeStore()
        let now = Date()
        try await store.storeEpisodePlots(
            [plot(1, title: "Eins")], tmdbID: 1396, season: 1, contentLanguage: .german, now: now.addingTimeInterval(-29 * day)
        )
        #expect(try await store.cachedEpisodePlots(tmdbID: 1396, season: 1, contentLanguage: .german, now: now) != nil)

        try await store.storeEpisodePlots(
            [plot(1, title: "Eins")], tmdbID: 1396, season: 1, contentLanguage: .german, now: now.addingTimeInterval(-31 * day)
        )
        #expect(try await store.cachedEpisodePlots(tmdbID: 1396, season: 1, contentLanguage: .german, now: now) == nil)
    }

    @Test @MainActor func aRowWithAnotherPayloadVersionCountsAsExpired() async throws {
        let (store, container) = try Fixture.makeStore()
        let context = ModelContext(container)
        context.insert(CachedTMDBSeason(
            tmdbID: 1396, seasonNumber: 1, payload: Data("[]".utf8),
            contentLanguageRawValue: "de-DE", payloadVersion: CachedTMDBSeason.currentPayloadVersion + 1
        ))
        try context.save()

        #expect(try await store.cachedEpisodePlots(tmdbID: 1396, season: 1, contentLanguage: .german) == nil)
    }

    /// Eine unlesbare Nutzlast gilt als abgelaufen (nil, Neuabruf) — nicht als leere Staffel.
    @Test @MainActor func aBrokenPayloadCountsAsExpiredNotAsAnEmptySeason() async throws {
        let (store, container) = try Fixture.makeStore()
        let context = ModelContext(container)
        context.insert(CachedTMDBSeason(
            tmdbID: 1396, seasonNumber: 1, payload: Data("kaputt".utf8), contentLanguageRawValue: "de-DE"
        ))
        try context.save()

        #expect(try await store.cachedEpisodePlots(tmdbID: 1396, season: 1, contentLanguage: .german) == nil)
    }

    /// Das Gegenstück: Eine korrekt gespeicherte leere Staffel bleibt `[]` — auch über eine zweite Lesung.
    @Test @MainActor func aProperlyStoredEmptySeasonIsEmptyNotMissing() async throws {
        let (store, container) = try Fixture.makeStore()
        try await store.storeEpisodePlots([], tmdbID: 1396, season: 1, contentLanguage: .german)

        #expect(try await store.cachedEpisodePlots(tmdbID: 1396, season: 1, contentLanguage: .german) == [])
        let row = try #require(try ModelContext(container).fetch(FetchDescriptor<CachedTMDBSeason>()).first)
        #expect(row.payload == Data("[]".utf8))
    }

    @Test func writingTheSameSeasonTwiceIsHarmless() async throws {
        let (store, container) = try Fixture.makeStore()
        let plots = [plot(1, title: "Eins")]
        try await store.storeEpisodePlots(plots, tmdbID: 1396, season: 1, contentLanguage: .german)
        try await store.storeEpisodePlots(plots, tmdbID: 1396, season: 1, contentLanguage: .german)

        #expect(try seasonRowCount(container) == 1)
    }

    @Test func aCancelledWriteStoresNothing() async throws {
        let (store, container) = try Fixture.makeStore()
        let task = Task {
            try? await Task.sleep(for: .seconds(10))
            try await store.storeEpisodePlots([plot(1, title: "Eins")], tmdbID: 1396, season: 1, contentLanguage: .german)
        }
        task.cancel()
        _ = await task.result

        #expect(try seasonRowCount(container) == 0)
    }
}
