import Foundation
import SwiftData
import Testing
import IPTVModels
@testable import IPTVSync

/// B-979 PR 1: Favoriten als Quelle der Start-Bühne — Speicher, Fassade, Entscheidungen, Zählung.
@MainActor
@Suite struct HeroStageFavoritesTests {
    private let sourceID = UUID()

    private func makeDefaults() throws -> UserDefaults {
        let suite = "HeroStageFavoritesTests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defaults.removePersistentDomain(forName: suite)
        return defaults
    }

    private func revision(_ defaults: UserDefaults) -> Int {
        defaults.integer(forKey: HeroGroupSelectionPersistence.revisionKey)
    }

    // MARK: - Speicher

    @Test func favoritesKeyLiesUnderTheResetPrefixAndNeverCollidesWithTheCategoryKey() {
        let favorites = HeroStageFavoritesStorageKey(sourceID: sourceID).rawValue
        #expect(SourceScopedDefaultsReset.matches(favorites))
        #expect(favorites != HeroGroupSelectionStorageKey(sourceID: sourceID).rawValue)
        #expect(!SourceScopedDefaultsReset.preservedKeys.contains(favorites))
    }

    @Test func appResetPrefixClearsTheFavoritesSwitch() throws {
        let defaults = try makeDefaults()
        HeroStageSelectionPersistence.apply(.favorites, sourceID: sourceID, defaults: defaults)
        let domain = defaults.dictionaryRepresentation()
        let removed = SourceScopedDefaultsReset.keysToRemove(in: domain)
        #expect(removed.contains(HeroStageFavoritesStorageKey(sourceID: sourceID).rawValue))
    }

    @Test func theSwitchIsPerSource() throws {
        let defaults = try makeDefaults()
        let other = UUID()
        HeroStageSelectionPersistence.apply(.favorites, sourceID: sourceID, defaults: defaults)
        #expect(HeroStageFavoritesPersistence.isChosen(sourceID: sourceID, defaults: defaults))
        #expect(!HeroStageFavoritesPersistence.isChosen(sourceID: other, defaults: defaults))
    }

    // MARK: - Fassade und Revision

    @Test func eachChangeBumpsTheRevisionExactlyOnce() throws {
        let defaults = try makeDefaults()
        #expect(HeroStageSelectionPersistence.apply(.category("Action"), sourceID: sourceID, defaults: defaults))
        #expect(revision(defaults) == 1)
        // Favoriten ändern nur den Schalter, die Kategorie bleibt.
        #expect(HeroStageSelectionPersistence.apply(.favorites, sourceID: sourceID, defaults: defaults))
        #expect(revision(defaults) == 2)
        #expect(HeroGroupSelectionPersistence.stored(sourceID: sourceID, defaults: defaults) == .selected(groupTitle: "Action"))
        // Dieselbe gemerkte Kategorie zurück ändert nur den Schalter — und muss trotzdem neu bauen.
        #expect(HeroStageSelectionPersistence.apply(.category("Action"), sourceID: sourceID, defaults: defaults))
        #expect(revision(defaults) == 3)
        #expect(!HeroStageFavoritesPersistence.isChosen(sourceID: sourceID, defaults: defaults))
    }

    @Test func noChangeNoRevision() throws {
        let defaults = try makeDefaults()
        HeroStageSelectionPersistence.apply(.favorites, sourceID: sourceID, defaults: defaults)
        let before = revision(defaults)
        #expect(!HeroStageSelectionPersistence.apply(.favorites, sourceID: sourceID, defaults: defaults))
        #expect(revision(defaults) == before)
        // Folgt-Standard bei bereits „unset" und ausgeschaltetem Schalter: keine Änderung.
        let fresh = try makeDefaults()
        #expect(!HeroStageSelectionPersistence.apply(.followDefault, sourceID: sourceID, defaults: fresh))
        #expect(revision(fresh) == 0)
    }

    @Test func favoritesKeepsAnUnsetCategoryUnset() throws {
        let defaults = try makeDefaults()
        HeroStageSelectionPersistence.apply(.favorites, sourceID: sourceID, defaults: defaults)
        #expect(HeroGroupSelectionPersistence.stored(sourceID: sourceID, defaults: defaults) == .unset)
    }

    @Test func followDefaultClearsBothValuesWithOneBump() throws {
        let defaults = try makeDefaults()
        HeroStageSelectionPersistence.apply(.category("Action"), sourceID: sourceID, defaults: defaults)
        HeroStageSelectionPersistence.apply(.favorites, sourceID: sourceID, defaults: defaults)
        let before = revision(defaults)
        #expect(HeroStageSelectionPersistence.apply(.followDefault, sourceID: sourceID, defaults: defaults))
        #expect(revision(defaults) == before + 1)
        #expect(HeroGroupSelectionPersistence.stored(sourceID: sourceID, defaults: defaults) == .unset)
        #expect(!HeroStageFavoritesPersistence.isChosen(sourceID: sourceID, defaults: defaults))
    }

    @Test func categoryNilMeansWithoutGroupAndStaysExplicit() throws {
        let defaults = try makeDefaults()
        HeroStageSelectionPersistence.apply(.category(nil), sourceID: sourceID, defaults: defaults)
        #expect(HeroGroupSelectionPersistence.stored(sourceID: sourceID, defaults: defaults) == .selected(groupTitle: nil))
    }

    // MARK: - Entscheidungen

    @Test func offerFollowsTheCount() {
        #expect(!HeroStageSourceDecision.offersFavorites(favoriteCount: 0))
        #expect(HeroStageSourceDecision.offersFavorites(favoriteCount: 1))
    }

    @Test func effectiveSourceFallsBackWithoutFavoritesButKeepsTheChoice() {
        #expect(HeroStageSourceDecision.effective(favoritesChosen: true, favoriteCount: 3) == .favorites)
        #expect(HeroStageSourceDecision.effective(favoritesChosen: true, favoriteCount: 0) == .category)
        #expect(HeroStageSourceDecision.effective(favoritesChosen: false, favoriteCount: 3) == .category)
        #expect(HeroStageSourceDecision.settingsLabel(favoritesChosen: true, favoriteCount: 2) == .favorites)
        #expect(HeroStageSourceDecision.settingsLabel(favoritesChosen: true, favoriteCount: 0) == .category)
    }

    @Test func theSwitchSurvivesTheLastFavoriteAndComesBack() throws {
        let defaults = try makeDefaults()
        HeroStageSelectionPersistence.apply(.favorites, sourceID: sourceID, defaults: defaults)
        let chosen = HeroStageFavoritesPersistence.isChosen(sourceID: sourceID, defaults: defaults)
        #expect(HeroStageSourceDecision.effective(favoritesChosen: chosen, favoriteCount: 0) == .category)
        #expect(HeroStageFavoritesPersistence.isChosen(sourceID: sourceID, defaults: defaults))
        #expect(HeroStageSourceDecision.effective(favoritesChosen: chosen, favoriteCount: 1) == .favorites)
    }

    @Test func visibleKindsFollowTheSections() {
        #expect(HeroStageSourceDecision.visibleKinds(visibleSections: [.home, .films, .series, .liveTV]) == [.vod, .series])
        #expect(HeroStageSourceDecision.visibleKinds(visibleSections: [.home, .series, .liveTV]) == [.series])
        #expect(HeroStageSourceDecision.visibleKinds(visibleSections: [.home, .films]) == [.vod])
        #expect(HeroStageSourceDecision.visibleKinds(visibleSections: [.home, .liveTV]).isEmpty)
    }

    // MARK: - Favoriten-Hilfen

    private func favorite(
        _ id: String, kind: ChannelKind = .vod, source: UUID? = nil, series: String? = nil, sort: Int = 0
    ) -> FavoriteChannel {
        let row = FavoriteChannel(channelStreamID: id, sourceID: source ?? sourceID, kind: kind)
        row.seriesKey = series
        row.sortIndex = sort
        return row
    }

    @Test func movieIDsKeepOnlyThisSourcesMoviesWithoutDuplicates() {
        let rows = [
            favorite("m2", sort: 2), favorite("m1", sort: 1), favorite("m1", sort: 3),
            favorite("l1", kind: .live), favorite("s1", kind: .series),
            favorite("", series: "serie"), favorite("fremd", source: UUID())
        ]
        #expect(HeroStageFavorites.movieStreamIDs(in: rows, sourceID: sourceID) == ["m1", "m2"])
    }

    @Test func fingerprintChangesWithAStarAndIgnoresOtherKinds() {
        let one = [favorite("m1")]
        let two = [favorite("m1"), favorite("m2")]
        #expect(HeroStageFavorites.fingerprint(of: one, sourceID: sourceID)
            != HeroStageFavorites.fingerprint(of: two, sourceID: sourceID))
        #expect(HeroStageFavorites.fingerprint(of: one, sourceID: sourceID)
            == HeroStageFavorites.fingerprint(of: one + [favorite("l1", kind: .live)], sourceID: sourceID))
    }

    @Test func identitiesSplitMoviesXtreamSeriesAndDirectorySeries() {
        let rows = [
            favorite("m1", sort: 1), favorite("x1", kind: .series, sort: 2), favorite("x1", kind: .series, sort: 3),
            favorite("", kind: .series, series: "serie-a", sort: 4), favorite("", kind: .series, series: "serie-a", sort: 5),
            favorite("l1", kind: .live), favorite("fremd", kind: .series, source: UUID())
        ]
        rows[3].seriesGroupTitle = ""
        rows[4].seriesGroupTitle = nil
        let identities = HeroStageFavorites.identities(in: rows, sourceID: sourceID)
        #expect(identities.movieStreamIDs == ["m1"])
        #expect(identities.xtreamSeriesStreamIDs == ["x1"])
        // Leere und fehlende Gruppe sind derselbe Eimer (gefaltet wie in `FavoriteRepository`), also nur ein Eintrag.
        #expect(identities.directorySeries == [CachedSeriesLookup.Key(seriesKey: "serie-a", groupTitle: nil)])
        #expect(!identities.isEmpty)
        #expect(HeroStageFavorites.identities(in: [favorite("l1", kind: .live)], sourceID: sourceID).isEmpty)
    }

    @Test func fingerprintChangesWithASeriesStar() {
        let movies = [favorite("m1")]
        #expect(HeroStageFavorites.fingerprint(of: movies, sourceID: sourceID)
            != HeroStageFavorites.fingerprint(of: movies + [favorite("x1", kind: .series)], sourceID: sourceID))
        #expect(HeroStageFavorites.fingerprint(of: movies, sourceID: sourceID)
            != HeroStageFavorites.fingerprint(of: movies + [favorite("", kind: .series, series: "k")], sourceID: sourceID))
    }

    @Test func countStateTreatsEverythingButAReadAsZero() {
        #expect(HeroStageFavoriteCountState.loading.count == 0)
        #expect(HeroStageFavoriteCountState.failed.count == 0)
        #expect(HeroStageFavoriteCountState.known(4).count == 4)
    }

    // MARK: - Zählung gegen den Katalog

    private func seededContainer(streamIDs: [String]) throws -> ModelContainer {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let generation = UUID()
        let meta = CachedSourceMeta(sourceID: sourceID, lastRefreshedAt: Date())
        for kind in ChannelKind.allCases { meta.setActiveChannelGeneration(generation, for: kind) }
        container.mainContext.insert(meta)
        for id in streamIDs {
            container.mainContext.insert(CachedChannel(
                streamID: id, name: "Film \(id)", groupTitle: "Kino", kind: .vod,
                sourceID: sourceID, generation: generation
            ))
        }
        try container.mainContext.save()
        return container
    }

    @Test func orphanedFavoritesDoNotCount() async throws {
        let container = try seededContainer(streamIDs: ["m1", "m2"])
        let cache = ChannelCacheRepository.make(modelContainer: container)
        let count = try await cache.heroStageMovieFavoriteCount(
            sourceID: sourceID, streamIDs: ["m1", "m2", "weg"], locks: .off
        )
        #expect(count == 2)
        #expect(try await cache.heroStageMovieFavoriteCount(sourceID: sourceID, streamIDs: [], locks: .off) == 0)
    }

    /// Serien zählen mit (E1 inkl. Serien): Filme, Xtream-Serien (Kanalzeile) und M3U-Serien (Verzeichnis) — Verwaiste nicht.
    @Test func moviesAndBothSeriesFormsCountAndOrphansDoNot() async throws {
        let container = try seededContainer(streamIDs: ["m1"])
        let generation = try #require(
            container.mainContext.fetch(FetchDescriptor<CachedSourceMeta>()).first?.activeChannelGeneration(for: .series)
        )
        container.mainContext.insert(CachedChannel(
            streamID: "x1", name: "Serie x1", groupTitle: "Serien", kind: .series, sourceID: sourceID, generation: generation
        ))
        container.mainContext.insert(CachedSeries(
            sourceID: sourceID, groupTitle: "Serien", seriesKey: "dir-1", displayTitle: "Verzeichnis", generation: generation
        ))
        try container.mainContext.save()
        var identities = HeroStageFavoriteIdentities()
        identities.movieStreamIDs = ["m1", "weg"]
        identities.xtreamSeriesStreamIDs = ["x1", "weg"]
        identities.directorySeries = [
            CachedSeriesLookup.Key(seriesKey: "dir-1", groupTitle: "Serien"),
            CachedSeriesLookup.Key(seriesKey: "weg", groupTitle: "Serien")
        ]
        let cache = ChannelCacheRepository.make(modelContainer: container)
        #expect(try await cache.heroStageFavoriteCount(sourceID: sourceID, identities: identities, locks: .off) == 3)
        #expect(try await cache.heroStageFavoriteCount(
            sourceID: sourceID, identities: identities, locks: .lockEverything
        ) == 0)
        #expect(try await cache.heroStageFavoriteCount(
            sourceID: sourceID, identities: HeroStageFavoriteIdentities(), locks: .off
        ) == 0)
    }

    @Test func everythingLockedCountsNothing() async throws {
        let container = try seededContainer(streamIDs: ["m1"])
        let cache = ChannelCacheRepository.make(modelContainer: container)
        #expect(try await cache.heroStageMovieFavoriteCount(
            sourceID: sourceID, streamIDs: ["m1"], locks: .lockEverything
        ) == 0)
    }
}
