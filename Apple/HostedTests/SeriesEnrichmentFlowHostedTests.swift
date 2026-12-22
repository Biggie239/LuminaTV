import Foundation
import Testing
import SwiftData
import IPTVMetadata
import IPTVModels
import IPTVProviders
import IPTVSync
@testable import IPTVPlayer_iOS

/// Die Ladeabläufe der Serien-Detailseiten (Xtream und M3U) mit Transportzähler (B-902 PR 5c): Anfragen kalt und
/// warm, Sprachwechsel, Fehler bleiben wiederholbar, Bestand ohne Zugangsmittel, Folgentexte je Staffel.
///
/// Zähltests (Plan 10.8): 1 / 2 / 3 Anfragen gelten für eine **erfolgreiche** kalte Auflösung; „0 warm" setzt
/// gültige Werk- und Zusatzdaten voraus. Staffelabrufe zählen getrennt (1 deutsch, +1 englisch bei Lücken).
@Suite struct SeriesEnrichmentFlowHostedTests {
    // MARK: - Bausteine

    /// Die Panel-Basis einer Xtream-Serie: Name, Jahr und Kennung des Anbieters, damit die Zuordnung
    /// vertrauenswürdig ist.
    static func panel(name: String = "Breaking Bad", tmdbID: Int? = 1_396, year: Int? = 2_008) -> XtreamSeriesInfo {
        XtreamSeriesInfo(
            info: XtreamSeriesDetail(
                name: name, cover: nil, plot: "Anbietertext", cast: "Anbieter Eins, Anbieter Zwei", genre: "Anbietergenre",
                categoryID: nil, tmdbID: tmdbID, rating: "5.0", releaseDate: year.map { "\($0)-01-20" },
                backdropPath: ["https://provider.example/b.jpg"]
            ),
            seasons: nil, episodesBySeasonNumber: [:]
        )
    }

    /// Ein TMDB-Serientitel mit deutschen und englischen Texten und zwei Staffeln.
    static func tmdbSeries(id: Int = 1_396, name: String = "Breaking Bad", year: Int = 2_008) -> TMDBHostedFake.Title {
        var title = TMDBHostedFake.Title(id, name, file: "tmdb.jpg", type: .tv, year: year, rating: 8.9, votes: 9_000)
        title.genreDE = "Drama"
        title.genreEN = "Crime"
        title.overviewDE = "TMDB-Text"
        title.overviewEN = "TMDB text"
        title.englishName = "\(name) EN"
        title.seasons[1] = [
            .init(1, nameDE: "Pilot", overviewDE: "Deutscher Text eins", nameEN: "Pilot EN", overviewEN: "English one"),
            .init(2, nameDE: "Zweite", overviewDE: "Deutscher Text zwei", nameEN: "Second EN", overviewEN: "English two"),
        ]
        return title
    }

    private func source(_ kind: SourceKind = .xtream) -> SourceSnapshot {
        SourceSnapshot(id: UUID(), kind: kind, displayName: "Test", credentialRef: UUID(), createdAt: Date())
    }

    /// Der Ablauf des Bildschirms: kalt öffnen, Stand in die Sitzung legen (TMDB-Anteil nur vollständig), erneut öffnen.
    @MainActor
    struct SeriesVisits {
        let fake: TMDBHostedFake
        let container: ModelContainer
        let store: TMDBTitleStore
        let session = DetailMetadataStore(catalogGeneration: DetailCatalogGeneration())
        let source: SourceSnapshot
        let info: XtreamSeriesInfo
        /// Der rohe Katalogname, unter dem die Kachel die Serie sucht.
        let catalogTitle: String
        /// Die Kennung des Anbieters aus der Katalogzeile (Listenkennung), falls die Kachel eine kennt.
        let listTMDBID: Int?

        init(
            fake: TMDBHostedFake, source: SourceSnapshot, info: XtreamSeriesInfo = SeriesEnrichmentFlowHostedTests.panel(),
            catalogTitle: String = "Breaking Bad", listTMDBID: Int? = nil
        ) throws {
            self.fake = fake
            self.source = source
            self.info = info
            self.catalogTitle = catalogTitle
            self.listTMDBID = listTMDBID
            container = try ModelContainerFactory.makeInMemoryContainer()
            store = TMDBTitleStore.make(modelContainer: container)
        }

        func key(language: MetadataContentLanguage = .german, keyGeneration: Int = 0) -> DetailSessionKey {
            DetailSessionKey(
                sourceID: source.id, itemID: "1",
                policyFingerprint: DetailSessionIdentity.tmdbPolicyFingerprint(
                    keyGeneration: keyGeneration, contentLanguage: language,
                    resolveKey: { ResolvedTMDBKey(apiKey: "hosted-test-key", fingerprint: "hosted-fp") }
                )
            )
        }

        func refreshSource() throws {
            let context = ModelContext(container)
            context.insert(CachedSourceMeta(sourceID: source.id, lastRefreshedAt: Date()))
            try context.save()
        }

        func flow(
            hasKey: Bool = true, language: MetadataContentLanguage = .german, memo: CardArtworkLoader? = nil
        ) -> SeriesEnrichmentFlow {
            SeriesEnrichmentFlow(
                store: store, makeAccess: { [fake] in hasKey ? fake.access : nil }, rejectionMemo: memo,
                catalogTitle: catalogTitle, detailTitle: info.info?.name, detailYear: info.info?.releaseYear,
                providerTMDBID: info.info?.tmdbID ?? listTMDBID, sourceID: source.id, contentLanguage: language
            )
        }

        /// So öffnet die Seite: gehaltener Stand aus der Sitzung, danach Ablauf und Ablage. Die Folgenliste wird
        /// immer abgelegt, der TMDB-Anteil nur, wenn er vollständig war.
        @discardableResult
        func open(
            hasKey: Bool = true, language: MetadataContentLanguage = .german, useSession: Bool = true,
            memo: CardArtworkLoader? = nil
        ) async throws -> SeriesEnrichmentFlow.Outcome {
            let sessionKey = key(language: language)
            let held = useSession ? session.seriesState(for: sessionKey)?.tmdb : nil
            let outcome = try await flow(hasKey: hasKey, language: language, memo: memo).run(held: held)
            let tmdb = outcome.isComplete ? SeriesTMDBState.resolved(match: outcome.match, rich: outcome.rich) : nil
            session.store(.init(info: info, tmdb: tmdb), for: sessionKey, generation: 0)
            return outcome
        }
    }

    // MARK: - Serie

    /// Kalt mit Kennung: ein Abruf; zweites Öffnen aus der Sitzung ohne Netz.
    @Test @MainActor func aSeriesSessionHitNeedsNoRequest() async throws {
        let fake = TMDBHostedFake(Self.tmdbSeries())
        let visits = try SeriesVisits(fake: fake, source: source())

        let first = try await visits.open()
        let afterFirst = fake.requestCount
        let second = try await visits.open()

        #expect(afterFirst == 1, "Kalt mit Kennung: genau ein Detailabruf.")
        #expect(fake.detailPaths == ["/3/tv/1396"])
        #expect(fake.requestCount == afterFirst, "Zweites Öffnen braucht keine Anfrage.")
        #expect(first.isComplete && second.isComplete)
        #expect(first.match != nil && first.rich != nil && second.rich == first.rich && second.match == first.match)
    }

    /// Kalt: ohne Kennung Suche plus Detailabruf, mit zurückgewiesener Kennung 404, Suche, Detailabruf — und die
    /// Seite teilt das Rückweisungsgedächtnis mit den Kacheln.
    @Test @MainActor func requestCountsColdWithoutAndWithARejectedID() async throws {
        let byName = TMDBHostedFake(Self.tmdbSeries())
        let nameVisits = try SeriesVisits(fake: byName, source: source(), info: Self.panel(tmdbID: nil))
        try await nameVisits.open()

        let rejecting = TMDBHostedFake(Self.tmdbSeries())
        let rejectVisits = try SeriesVisits(fake: rejecting, source: source(), info: Self.panel(tmdbID: 999))
        let memo = rejecting.makeLoader(container: rejectVisits.container, store: rejectVisits.store)
        let rejected = try await rejectVisits.open(memo: memo)
        let identity = try #require(EnrichmentIdentity(title: "Breaking Bad", mediaType: .tv, providerTMDBID: 999))
        let effective = await memo.effectiveIdentity(identity)

        #expect(byName.requestCount == 2, "Ohne Kennung: Suche plus Detailabruf.")
        #expect(rejecting.requestCount == 3, "Zurückgewiesen: 404, Suche, Detailabruf.")
        #expect(rejected.match?.details.tmdbID == 1_396)
        #expect(effective.providerTMDBID == nil, "Die Kachel kennt die zurückgewiesene Kennung jetzt auch.")
    }

    /// Die Katalogkennung (Kachel) gilt, wenn das Panel keine liefert — ein Abruf über die Kennung, keine Suche.
    @Test @MainActor func theCatalogIDIsUsedWhenThePanelHasNone() async throws {
        let fake = TMDBHostedFake(Self.tmdbSeries())
        let visits = try SeriesVisits(fake: fake, source: source(), info: Self.panel(tmdbID: nil), listTMDBID: 1_396)

        let outcome = try await visits.open()

        #expect(fake.requestCount == 1 && fake.searchQueries.isEmpty)
        #expect(outcome.match?.quality == .trusted)
    }

    /// Nach einer Quellenaktualisierung gilt die Sitzung nicht mehr für die reichen Angaben: genau ein Abruf mehr.
    @Test @MainActor func aSourceRefreshFetchesTheRichDetailExactlyOnceMore() async throws {
        let fake = TMDBHostedFake(Self.tmdbSeries())
        let visits = try SeriesVisits(fake: fake, source: source())
        try await visits.open()
        let before = fake.requestCount

        try visits.refreshSource()
        let outcome = try await visits.open(useSession: false)

        #expect(fake.requestCount - before == 1, "Nach der Quellenaktualisierung ein Detailabruf.")
        #expect(outcome.isComplete && outcome.rich != nil)
    }

    /// Ein früher misslungener Lauf bleibt nicht in der Sitzung stehen: Der TMDB-Anteil fehlt dort, der nächste
    /// Besuch löst erneut auf; die Folgenliste bleibt gehalten.
    @Test @MainActor func aFailedSeriesMatchIsRetriedOnTheNextOpening() async throws {
        let fake = TMDBHostedFake(Self.tmdbSeries())
        let visits = try SeriesVisits(fake: fake, source: source(), info: Self.panel(tmdbID: nil))
        fake.fail(withStatus: 500)
        let failed = try await visits.open()
        fake.fail(withStatus: nil)

        let held = try #require(visits.session.seriesState(for: visits.key()))
        let recovered = try await visits.open()

        #expect(!failed.isComplete && failed.match == nil)
        #expect(held.tmdb == nil, "Der unvollständige Stand liegt nicht als fertig in der Sitzung, die Folgenliste schon.")
        #expect(recovered.isComplete && recovered.match?.details.tmdbID == 1_396 && recovered.rich != nil)
    }

    /// Der Treffer aus dem lokalen Speicher kostet keinen Abruf und gleicht dem aufgelösten.
    @Test @MainActor func aKnownSeriesMatchComesFromTheLocalStoreWithoutARequest() async throws {
        let fake = TMDBHostedFake(Self.tmdbSeries())
        let visits = try SeriesVisits(fake: fake, source: source())
        let beforeAnyVisit = await visits.flow().knownMatch()
        let resolved = try await visits.open()
        let requestsAfterVisit = fake.requestCount

        let known = await visits.flow(hasKey: false).knownMatch()

        #expect(beforeAnyVisit == nil, "Kalt gibt es nichts zu zeigen; das Anbieterbild bleibt der Stand.")
        #expect(known?.details.tmdbID == resolved.match?.details.tmdbID && known?.quality == resolved.match?.quality)
        #expect(fake.requestCount == requestsAfterVisit, "Der Blick in den Speicher fragt nicht nach.")
    }

    /// Ohne Zugangsmittel: Der Bestand bleibt sichtbar (Treffer samt reichen Angaben), ohne Anfrage und ohne
    /// Fehlerbild; ohne Bestand bleibt nur die Anbieterbasis.
    @Test @MainActor func withoutAKeyTheStoredSeriesDataIsStillVisibleAndNothingIsRequested() async throws {
        let fake = TMDBHostedFake(Self.tmdbSeries())
        let visits = try SeriesVisits(fake: fake, source: source())
        let enriched = try await visits.open()
        let requestsBefore = fake.requestCount

        let offline = try await visits.open(hasKey: false, useSession: false)
        let nothingStored = try await SeriesVisits(fake: TMDBHostedFake(Self.tmdbSeries()), source: source())
            .open(hasKey: false)

        #expect(offline.match?.details.tmdbID == enriched.match?.details.tmdbID && offline.rich == enriched.rich)
        #expect(offline.isComplete)
        #expect(fake.requestCount == requestsBefore)
        #expect(nothingStored.match == nil && nothingStored.rich == nil && !nothingStored.isComplete)
    }

    /// Dieselbe Sitzung deutsch, dann englisch: Titel, Genre und Beschreibung folgen der Sprache, der Wechsel
    /// kostet genau einen Abruf, und der deutsche Stand liegt unverändert in der Sitzung.
    @Test @MainActor func aLanguageSwitchWithTheSameSessionRefetchesOnceAndShowsEnglish() async throws {
        let fake = TMDBHostedFake(Self.tmdbSeries())
        let visits = try SeriesVisits(fake: fake, source: source(), info: Self.panel(name: "Anbieter-Serie"))

        let german = try await visits.open(language: .german)
        let afterGerman = fake.requestCount
        let english = try await visits.open(language: .english)
        let afterEnglish = fake.requestCount
        try await visits.open(language: .english)
        let backToGerman = try await visits.open(language: .german)

        func shown(_ outcome: SeriesEnrichmentFlow.Outcome, _ language: MetadataContentLanguage) -> SeriesDetailDisplay {
            SeriesDetailDisplay.xtream(
                seriesTitle: "Breaking Bad", logoURL: nil, info: visits.info,
                tmdb: SeriesTMDBState.resolved(match: outcome.match, rich: outcome.rich), contentLanguage: language
            )
        }
        #expect(shown(german, .german).title == "Breaking Bad")
        #expect(shown(german, .german).fields.genre == "Drama" && shown(german, .german).fields.plot == "TMDB-Text")
        #expect(shown(english, .english).title == "Breaking Bad EN")
        #expect(shown(english, .english).fields.genre == "Crime" && shown(english, .english).fields.plot == "TMDB text")
        #expect(afterEnglish - afterGerman == 1, "Der Sprachwechsel kostet genau einen Abruf.")
        #expect(fake.requestCount == afterEnglish, "Englisch warm und der deutsche Stand aus der Sitzung: 0.")
        #expect(shown(backToGerman, .german).title == "Breaking Bad")
    }

    /// Weder ein neuer Schlüssel noch eine andere Inhaltssprache darf einen Stand aus der Sitzung holen, der unter
    /// dem alten Abdruck abgelegt wurde.
    @Test @MainActor func aSessionStateDoesNotCrossAKeyOrLanguageChange() async throws {
        let visits = try SeriesVisits(fake: TMDBHostedFake(Self.tmdbSeries()), source: source())
        try await visits.open()

        #expect(visits.session.seriesState(for: visits.key()) != nil)
        #expect(visits.session.seriesState(for: visits.key(language: .english)) == nil)
        #expect(visits.session.seriesState(for: visits.key(keyGeneration: 1)) == nil)
    }

    /// M3U: kein Panel, kein Jahr, keine Kennung — die Identität ist der Verzeichnisname; Suche plus Detailabruf.
    @Test @MainActor func aPlaylistSeriesResolvesByNameWithoutAProviderID() async throws {
        let fake = TMDBHostedFake(Self.tmdbSeries())
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let flow = SeriesEnrichmentFlow(
            store: TMDBTitleStore.make(modelContainer: container), makeAccess: { fake.access }, rejectionMemo: nil,
            catalogTitle: "Breaking Bad (2008)", detailTitle: nil, detailYear: nil, providerTMDBID: nil,
            sourceID: UUID(), contentLanguage: .german
        )

        let outcome = try await flow.run(held: nil)

        #expect(fake.requestCount == 2)
        #expect(outcome.match?.quality == .trusted, "Das Jahr im Verzeichnisnamen macht die Zuordnung vertrauenswürdig.")
        #expect(outcome.isComplete)
    }

}

// MARK: - Folgentexte

extension SeriesEnrichmentFlowHostedTests {

    private func plotFlow(
        _ fake: TMDBHostedFake, store: TMDBTitleStore, hasKey: Bool = true, language: MetadataContentLanguage = .german
    ) -> EpisodePlotFlow {
        EpisodePlotFlow(store: store, makeAccess: { hasKey ? fake.access : nil }, contentLanguage: language)
    }

    /// Deutsch vollständig: eine Anfrage; warm keine; die Texte kommen mit Titel und sind je Folge zugeordnet.
    @Test @MainActor func aCompleteGermanSeasonCostsOneRequestAndWarmCostsNone() async throws {
        let fake = TMDBHostedFake(Self.tmdbSeries())
        let store = TMDBTitleStore.make(modelContainer: try ModelContainerFactory.makeInMemoryContainer())
        let flow = plotFlow(fake, store: store)

        let cold = try #require(try await flow.plots(tmdbID: 1_396, season: 1))
        let afterCold = fake.requestCount
        _ = try await flow.plots(tmdbID: 1_396, season: 1)

        #expect(afterCold == 1 && fake.seasonFetchLanguages == ["de-DE"])
        #expect(fake.requestCount == afterCold)
        let index = EpisodePlotIndex(cold, season: 1)
        #expect(index.title(forEpisode: 2, inSeason: 1) == "Zweite")
        #expect(index.plot(forEpisode: 1, inSeason: 1) == "Deutscher Text eins")
    }

    /// Lücken im Deutschen: genau ein zweiter, englischer Abruf; der englische Text steht neben dem deutschen.
    @Test @MainActor func aGermanSeasonWithGapsCostsOneExtraEnglishRequestAndAnEnglishSeasonNeverDoes() async throws {
        var title = Self.tmdbSeries()
        title.seasons[1] = [
            .init(1, nameDE: "Pilot", overviewDE: "Deutscher Text eins", nameEN: "Pilot EN", overviewEN: "English one"),
            .init(2, nameDE: nil, overviewDE: nil, nameEN: "Second EN", overviewEN: "English two"),
        ]
        let fake = TMDBHostedFake(title)
        let store = TMDBTitleStore.make(modelContainer: try ModelContainerFactory.makeInMemoryContainer())

        let german = try #require(try await plotFlow(fake, store: store).plots(tmdbID: 1_396, season: 1))
        let afterGerman = fake.requestCount
        _ = try await plotFlow(fake, store: store, language: .english).plots(tmdbID: 1_396, season: 1)

        #expect(afterGerman == 2 && fake.seasonFetchLanguages == ["de-DE", "en-US", "en-US"])
        #expect(fake.requestCount == afterGerman + 1, "Englisch: genau eine Anfrage, nie zwei.")
        let index = EpisodePlotIndex(german, season: 1)
        #expect(index.title(forEpisode: 2, inSeason: 1) == "Second EN", "Der englische Titel füllt die Lücke.")
        #expect(index.plot(forEpisode: 2, inSeason: 1) == nil)
        #expect(index.fallbackPlot(forEpisode: 2, inSeason: 1) == "English two")
    }

    /// Ohne Zugangsmittel erscheint gespeicherter Folgentext trotzdem; eine unbekannte Staffel (404) ist ein
    /// gespeicherter leerer Stand.
    @Test @MainActor func storedEpisodeTextsAreVisibleWithoutAKeyAndAnUnknownSeasonIsStoredEmpty() async throws {
        let fake = TMDBHostedFake(Self.tmdbSeries())
        let store = TMDBTitleStore.make(modelContainer: try ModelContainerFactory.makeInMemoryContainer())
        let stored = [SeasonEpisodePlot(seasonNumber: 1, episodeNumber: 1, title: "Pilot", plot: "Gespeichert")]
        try await store.storeEpisodePlots(stored, tmdbID: 1_396, season: 1, contentLanguage: .german)

        let offline = try await plotFlow(fake, store: store, hasKey: false).plots(tmdbID: 1_396, season: 1)
        let requestsAfterOffline = fake.requestCount
        let unknown = try await plotFlow(fake, store: store).plots(tmdbID: 1_396, season: 9)
        let unknownAgain = try await plotFlow(fake, store: store).plots(tmdbID: 1_396, season: 9)

        #expect(offline == stored && requestsAfterOffline == 0, "Gespeicherter Text: ohne Schlüssel, ohne Anfrage.")
        #expect(unknown == [] && unknownAgain == [])
        #expect(fake.seasonPaths == ["/3/tv/1396/season/9"], "Die 404-Antwort ist gespeichert: kein zweiter Abruf.")
    }

    /// Ein Text zum falschen Werk erscheint nie: Der Folgentext-Stand gilt nur für die Werknummer, für die er
    /// geladen wurde.
    @Test func episodeTextsAreOnlyShownForTheWorkTheyWereLoadedFor() {
        let plots = SeriesEpisodePlots(
            tmdbID: 1_396,
            index: EpisodePlotIndex([SeasonEpisodePlot(seasonNumber: 1, episodeNumber: 1, title: "Pilot", plot: "Text")], season: 1)
        )

        #expect(plots.index(for: 1_396).title(forEpisode: 1, inSeason: 1) == "Pilot")
        #expect(plots.index(for: 4_711).isEmpty, "Anderes Werk: kein Text des vorigen.")
        #expect(plots.index(for: nil).isEmpty)
        #expect(SeriesEpisodePlots.empty.index(for: 1_396).isEmpty)
    }

    // MARK: - Rückweg zur Kachel und vorläufiger Treffer

    /// Rückweg zur Kachel: Katalogkennung A ≠ Panelkennung B. Kalt genau das Budget der Detailseite (ein Abruf für
    /// B), **keine** zusätzliche Kartenanfrage für A; ein warmer Besuch 0.
    @Test @MainActor func theBackPathToTheTileAddsNoRequestForADifferingCatalogID() async throws {
        let fake = TMDBHostedFake(Self.tmdbSeries())
        let visits = try SeriesVisits(fake: fake, source: source(), info: Self.panel(tmdbID: 1_396), listTMDBID: 424)
        let tiles = RailArtworkStore(loader: fake.makeLoader(container: visits.container, store: visits.store))

        try await visits.open()
        await tiles.reloadFromEnrichment(title: "Breaking Bad", mediaType: .tv, listTMDBID: 424, detailTMDBID: 1_396)
        let cold = fake.requestCount
        try await visits.open()
        await tiles.reloadFromEnrichment(title: "Breaking Bad", mediaType: .tv, listTMDBID: 424, detailTMDBID: 1_396)

        #expect(cold == 1, "Kalt: nur der Detailabruf für B, keine Kartenanfrage für A.")
        #expect(fake.requestCount == cold, "Warm: 0 Anfragen.")
    }

    /// Vorläufiger Treffer A, verbindlich B (A antwortet 404): Für A gibt es weder einen Staffelabruf noch Texte;
    /// die Staffel von B wird erst nach dem verbindlichen Ergebnis geholt.
    @Test @MainActor func noSeasonRequestIsMadeForAProvisionalMatchThatTheResolutionDiscards() async throws {
        let fake = TMDBHostedFake(Self.tmdbSeries())
        let visits = try SeriesVisits(fake: fake, source: source(), info: Self.panel(tmdbID: nil, year: nil))
        let identity = try #require(EnrichmentIdentity(title: "Breaking Bad", mediaType: .tv))
        try await visits.store.store(
            TMDBTitleDetails(
                tmdbID: 424, mediaType: .tv, matchedTitle: "Breaking Bad", hasFullDetails: false,
                artworkLanguage: MetadataContentLanguage.german.rawValue
            ),
            searchKey: identity.searchKey
        )
        let store = visits.store

        let provisional = try #require(await visits.flow().knownMatch())
        let provisionalState = SeriesTMDBState(match: provisional, rich: nil)
        let beforeBinding = SeriesEpisodePlotRequest.tmdbID(for: provisionalState, isBinding: false)
        let outcome = try await visits.flow().run(held: nil)
        let bindingID = SeriesEpisodePlotRequest.tmdbID(
            for: SeriesTMDBState.resolved(match: outcome.match, rich: outcome.rich), isBinding: true
        )
        let plots = try await plotFlow(fake, store: store).plots(tmdbID: try #require(bindingID), season: 1)

        #expect(provisional.details.tmdbID == 424 && beforeBinding == nil, "Vorläufig: keine Nummer für Staffeln.")
        #expect(outcome.match?.details.tmdbID == 1_396 && bindingID == 1_396)
        #expect(fake.seasonPaths == ["/3/tv/1396/season/1"], "Nie ein Staffelabruf für A.")
        #expect(plots?.isEmpty == false)
        let storedForA = try await store.cachedEpisodePlots(tmdbID: 424, season: 1, contentLanguage: .german)
        #expect(storedForA == nil, "Für A wurde nichts gespeichert.")
    }

    /// Zulässiger gespeicherter Rückfall (kein Zugang): Der verbindliche Treffer ist der gespeicherte; seine
    /// gespeicherten Staffeltexte erscheinen ohne eine einzige Anfrage.
    @Test @MainActor func offlineWithAStoredMatchStillShowsTheStoredEpisodeTexts() async throws {
        let fake = TMDBHostedFake(Self.tmdbSeries())
        let visits = try SeriesVisits(fake: fake, source: source())
        let enriched = try await visits.open()
        _ = try await plotFlow(fake, store: visits.store).plots(tmdbID: 1_396, season: 1)
        let requests = fake.requestCount

        let offline = try await visits.open(hasKey: false, useSession: false)
        let id = SeriesEpisodePlotRequest.tmdbID(
            for: SeriesTMDBState.resolved(match: offline.match, rich: offline.rich), isBinding: true
        )
        let texts = try await plotFlow(fake, store: visits.store, hasKey: false).plots(tmdbID: try #require(id), season: 1)

        #expect(offline.match?.details.tmdbID == enriched.match?.details.tmdbID)
        #expect(texts?.map(\.title) == ["Pilot", "Zweite"])
        #expect(fake.requestCount == requests, "Offline: 0 Anfragen.")
    }
}
