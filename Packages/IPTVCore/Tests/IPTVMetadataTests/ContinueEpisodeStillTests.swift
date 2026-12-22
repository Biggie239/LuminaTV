import Foundation
import SwiftData
import Testing
import IPTVModels
import IPTVProviders
import IPTVSync
@testable import IPTVMetadata

/// „Weiterschauen" und das TMDB-Standbild (B-902 PR 5b, Nutzerentscheid): nur über die **Kennung des
/// Anbieters**, nur aus dem Speicher, nie über den Serientitel. Der Weg vom gespeicherten Anbieter-Eintrag zum Standbild
/// wird hier mit zwei **gleichnamigen** Serien und einer Staffel für das falsche Werk durchlaufen.
@Suite struct ContinueEpisodeStillTests {
    private let wrongStill = "https://image.tmdb.org/t/p/w300/falsch.jpg"
    private let rightStill = "https://image.tmdb.org/t/p/w300/richtig.jpg"

    private func list(tmdb: String?, episodeID: String) throws -> XtreamSeriesInfo {
        let tmdbField = tmdb.map { #","tmdb":"\#($0)""# } ?? ""
        let json = #"""
        {"info": {"name": "Dark"\#(tmdbField)},
         "episodes": {"1": [{"id": "\#(episodeID)", "episode_num": 2, "title": "x", "season": 1,
                             "info": {"movie_image": "https://provider.example/e.jpg"}}]}}
        """#
        return try JSONDecoder().decode(XtreamSeriesInfo.self, from: Data(json.utf8))
    }

    private func work(_ id: Int) -> TMDBTitleDetails {
        TMDBTitleDetails(
            tmdbID: id, mediaType: .tv, matchedTitle: "Dark", hasFullDetails: true,
            artworkLanguage: MetadataContentLanguage.current.rawValue
        )
    }

    private func season(_ still: String) -> [SeasonEpisodePlot] {
        [SeasonEpisodePlot(seasonNumber: 1, episodeNumber: 2, title: "Zwei", plot: nil, stillURL: still)]
    }

    private struct Rig {
        let cache: SeriesEpisodeListCache
        let tmdb: TMDBTitleStore
        let sourceID: UUID
    }

    /// Serie „7" mit Anbieter-Kennung 99, Serie „8" gleichen Namens **ohne** Kennung. Gespeichert: Werk 55 (Staffel mit
    /// fremdem Standbild, unter dem Namen „Dark" gefunden) und — je nach Fall — Werk 99.
    private func rig(storeRightWork: Bool, storeRightSeason: Bool) async throws -> Rig {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let sourceID = UUID()
        let context = ModelContext(container)
        let source = Source(kind: .xtream, displayName: "T")
        source.id = sourceID
        context.insert(source)
        try context.save()
        let cache = SeriesEpisodeListCache.make(modelContainer: container)
        try await cache.store(try list(tmdb: "99", episodeID: "701"), sourceID: sourceID, seriesID: "7")
        try await cache.store(try list(tmdb: nil, episodeID: "801"), sourceID: sourceID, seriesID: "8")
        let tmdb = TMDBTitleStore.make(modelContainer: container)
        let nameKey = try #require(EnrichmentIdentity(title: "Dark", mediaType: .tv)).searchKey
        try await tmdb.store(work(55), searchKey: nameKey)
        try await tmdb.storeEpisodePlots(season(wrongStill), tmdbID: 55, season: 1)
        if storeRightWork { try await tmdb.store(work(99), searchKey: "anderer-schluessel") }
        if storeRightSeason { try await tmdb.storeEpisodePlots(season(rightStill), tmdbID: 99, season: 1) }
        return Rig(cache: cache, tmdb: tmdb, sourceID: sourceID)
    }

    private func still(_ rig: Rig, episodeID: String, seriesID: String) async throws -> String? {
        let hit = try await rig.cache.episodeHit(episodeID: episodeID, sourceID: rig.sourceID, seriesIDs: [seriesID])
        guard let hit, let id = hit.providerTMDBID, let season = hit.seasonNumber, let number = hit.episodeNumber else {
            return nil
        }
        return await TMDBEnrichment.cachedEpisodeStill(
            providerTMDBID: id, season: season, episode: number, store: rig.tmdb
        )
    }

    /// Ohne Anbieter-Kennung (Serie „8", gleicher Name wie das Werk 55 im Speicher): kein Standbild, kein fremdes.
    @Test func aSeriesWithoutAProviderIDNeverGetsAForeignStill() async throws {
        let rig = try await rig(storeRightWork: true, storeRightSeason: true)

        #expect(try await still(rig, episodeID: "801", seriesID: "8") == nil)
    }

    /// Mit Anbieter-Kennung 99 und gespeicherter Werk- und Staffelzeile: genau das Standbild dieses Werks.
    @Test func aProviderIDWithStoredWorkAndSeasonGivesExactlyThatStill() async throws {
        let rig = try await rig(storeRightWork: true, storeRightSeason: true)

        #expect(try await still(rig, episodeID: "701", seriesID: "7") == rightStill)
    }

    /// Fehlt die Werkzeile oder die Staffelzeile zu genau dieser Nummer, gibt es kein Standbild — auch nicht das des
    /// gleichnamigen Werks 55.
    @Test func aMissingWorkOrSeasonRowForTheProviderIDGivesNoStill() async throws {
        let noWork = try await rig(storeRightWork: false, storeRightSeason: true)
        let noSeason = try await rig(storeRightWork: true, storeRightSeason: false)

        #expect(try await still(noWork, episodeID: "701", seriesID: "7") == nil)
        #expect(try await still(noSeason, episodeID: "701", seriesID: "7") == nil)
    }

    /// Die Kennung gilt nur für Serien: Ein gespeicherter Film gleicher Nummer zählt nicht.
    @Test func aMovieRowWithTheSameNumberIsNoSeriesWork() async throws {
        let rig = try await rig(storeRightWork: false, storeRightSeason: true)
        try await rig.tmdb.store(
            TMDBTitleDetails(
                tmdbID: 99, mediaType: .movie, matchedTitle: "Film", hasFullDetails: true,
                artworkLanguage: MetadataContentLanguage.current.rawValue
            ),
            searchKey: "film"
        )

        #expect(try await still(rig, episodeID: "701", seriesID: "7") == nil)
    }

    /// Der Schreibzähler ändert sich mit einer geschriebenen Staffel — daran erkennt „Weiterschauen" ohne Speicherzugriff,
    /// dass ein früheres „kein Standbild" neu zu prüfen ist.
    @Test func writingASeasonAdvancesTheStoreEpoch() async throws {
        let rig = try await rig(storeRightWork: true, storeRightSeason: false)
        let before = TMDBStoreEpoch.current

        try await rig.tmdb.storeEpisodePlots(season(rightStill), tmdbID: 99, season: 1)

        #expect(TMDBStoreEpoch.current > before)
        #expect(try await still(rig, episodeID: "701", seriesID: "7") == rightStill)
    }

    /// Eine neu gespeicherte oder aufgefrischte **Werkzeile** lässt den Zähler ebenfalls vorrücken: Ein früheres „kein
    /// Standbild" (Staffel da, Werkzeile fehlte) wird danach neu geprüft und findet das Bild.
    @Test func storingOrRefreshingAWorkRowAdvancesTheEpoch() async throws {
        let rig = try await rig(storeRightWork: false, storeRightSeason: true)
        #expect(try await still(rig, episodeID: "701", seriesID: "7") == nil, "Ausgangslage: Werkzeile fehlt.")
        let beforeInsert = TMDBStoreEpoch.current

        try await rig.tmdb.store(work(99), searchKey: "schluessel")
        let afterInsert = TMDBStoreEpoch.current
        try await rig.tmdb.store(work(99), searchKey: "schluessel", fetchedAt: Date().addingTimeInterval(60))

        #expect(afterInsert > beforeInsert)
        #expect(TMDBStoreEpoch.current > afterInsert, "Auch das Auffrischen zählt.")
        #expect(try await still(rig, episodeID: "701", seriesID: "7") == rightStill)
    }

    /// Wird die **Folgenliste des Anbieters** neu gespeichert — Kennung geändert oder entfernt —, rückt der Listen-Zähler
    /// vor und das Ergebnis gilt als überholt; die erneute Lesung liefert das alte Standbild nicht mehr.
    @Test func reStoringTheProviderListWithAChangedOrRemovedIDDropsTheOldStill() async throws {
        let rig = try await rig(storeRightWork: true, storeRightSeason: true)
        #expect(try await still(rig, episodeID: "701", seriesID: "7") == rightStill)
        let beforeRemoval = SeriesEpisodeListEpoch.current

        try await rig.cache.store(try list(tmdb: nil, episodeID: "701"), sourceID: rig.sourceID, seriesID: "7")
        let afterRemoval = SeriesEpisodeListEpoch.current
        let removed = try await still(rig, episodeID: "701", seriesID: "7")
        try await rig.cache.store(try list(tmdb: "55", episodeID: "701"), sourceID: rig.sourceID, seriesID: "7")
        let changed = try await still(rig, episodeID: "701", seriesID: "7")

        #expect(afterRemoval > beforeRemoval)
        #expect(SeriesEpisodeListEpoch.current > afterRemoval)
        #expect(removed == nil, "Kennung entfernt: das alte Standbild ist weg.")
        #expect(changed == wrongStill && changed != rightStill, "Kennung geändert: nur das Standbild der neuen Nummer.")
    }
}
