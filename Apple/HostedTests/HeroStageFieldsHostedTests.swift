import Foundation
import SwiftData
import Testing
import IPTVDesignSystem
@testable import IPTVMetadata
import IPTVModels
import IPTVProviders
import IPTVSync
@testable import IPTVPlayer_iOS

/// B-902 PR 4b: Was die **Bühne** sichtbar zeigt — an der Ausgabe von `HeroStageFields` mit bewusst
/// widersprüchlichen Daten (Anbieter sagt A, TMDB sagt B), je Güte der Zuordnung (Plan 5.1/5.2).
/// Vertrauenswürdig gewinnt TMDB; bei schwacher Zuordnung bleibt der Anbieter, und TMDB füllt nur Lücken.
@MainActor
@Suite struct HeroStageFieldsHostedTests {
    private static let quelle = UUID()
    private static let anbieterCover = "https://anbieter.example/cover.png"
    private static let tmdbPoster = "https://image.tmdb.org/t/p/w500/tmdb.jpg"
    private static let tmdbSzene = "https://image.tmdb.org/t/p/w1280/tmdb.jpg"
    private static let anbieterText = "Text des Anbieters"
    private static let tmdbText = "Text von TMDB"

    private struct Aufbau {
        let speicher: RailArtworkStore
        let container: ModelContainer
    }

    /// Ein Speicher mit einer **gespeicherten** TMDB-Zeile (Matrix, 1999, 7.4 bei 500 Stimmen) — kein
    /// Netz; `policy` nil heißt die Vorgabe des Speichers (`EnrichmentPolicy.standard`).
    private func aufbau(
        policy: (() -> EnrichmentPolicy)? = nil, mitZeile: Bool = true,
        plotDeu: String? = tmdbText, plotEng: String? = tmdbText
    ) async throws -> Aufbau {
        let behaelter = try ModelContainerFactory.makeInMemoryContainer()
        let ablage = TMDBTitleStore.make(modelContainer: behaelter)
        if mitZeile {
            let schluessel = try #require(EnrichmentIdentity(title: "The Matrix", mediaType: .movie)).searchKey
            try await ablage.store(
                TMDBTitleDetails(
                    tmdbID: 603, mediaType: .movie, posterURL: Self.tmdbPoster, backdropURL: Self.tmdbSzene,
                    plotDeu: plotDeu, plotEng: plotEng, genre: "Science-Fiction", year: 1999,
                    rating: "7.4", voteCount: 500, matchedTitle: "The Matrix", hasFullDetails: true
                ),
                searchKey: schluessel
            )
        }
        let loader = TMDBHostedFake().makeLoader(container: behaelter, store: ablage)
        let speicher = policy.map { RailArtworkStore(loader: loader, policy: $0) } ?? RailArtworkStore(loader: loader)
        return Aufbau(speicher: speicher, container: behaelter)
    }

    /// `id` belegt die Zuordnung (vertrauenswürdig); ohne Kennung und Jahr im Namen bleibt sie schwach.
    private func film(id: Int? = nil, cover: String? = anbieterCover, rating: String? = "6.1") -> CachedChannel {
        CachedChannel(
            streamID: "matrix-\(id ?? 0)", name: "The Matrix", logoURL: cover, kind: .vod, sourceID: Self.quelle,
            plot: Self.anbieterText, providerTMDBID: id, providerRating: rating
        )
    }

    private func felder(
        _ bed: Aufbau, _ karte: CachedChannel, providerPlot: String? = nil,
        provider: HeroProviderValues? = nil
    ) async -> HeroStageFields {
        await bed.speicher.loadIfNeeded(for: karte)
        return await HeroStageFields.resolve(
            for: karte, store: bed.speicher, provider: provider ?? HeroProviderValues(plot: providerPlot)
        )
    }

    // MARK: - Vertrauenswürdig: TMDB gewinnt

    @Test func aTrustedMatchShowsTMDBInEveryField() async throws {
        let bed = try await aufbau()
        let karte = film(id: 603)

        let ergebnis = await felder(bed, karte, providerPlot: Self.anbieterText)

        #expect(ergebnis.ratingText == "7.4", "TMDB-Wertung vor der Anbieter-Wertung 6.1.")
        #expect(ergebnis.overviewText == Self.tmdbText, "TMDB-Text vor dem Anbietertext der Split-Bühne.")
        #expect(ergebnis.genreText == "Science-Fiction")
        #expect(ergebnis.yearText == "1999")
        #expect(ergebnis.backdropURL == Self.tmdbSzene)
        #expect(!ergebnis.isWeakMatch)
    }

    @Test func aTrustedMatchChoosesTheTMDBPosterOverALivingProviderCover() async throws {
        let bed = try await aufbau()
        let karte = film(id: 603)
        await bed.speicher.loadIfNeeded(for: karte)

        let url = HeroStageFields.posterURL(for: karte, provider: Self.anbieterCover, store: bed.speicher)

        #expect(url?.absoluteString == Self.tmdbPoster)
    }

    // MARK: - Schwach: Anbieter bleibt, TMDB füllt Lücken

    @Test func aWeakMatchKeepsTheProviderRatingTextAndCover() async throws {
        let bed = try await aufbau()
        let karte = film()

        let ergebnis = await felder(bed, karte, providerPlot: Self.anbieterText)

        #expect(ergebnis.ratingText == "6.1", "Schwach: der Anbieter gewinnt die Wertung.")
        #expect(ergebnis.overviewText == Self.anbieterText, "Schwach: der Anbietertext der Split-Bühne bleibt.")
        #expect(ergebnis.isWeakMatch, "Szenenbild und spätere Anbieterangaben gehen dann vor (Plan 5.2).")
        #expect(
            HeroStageFields.posterURL(for: karte, provider: Self.anbieterCover, store: bed.speicher)?.absoluteString
                == Self.anbieterCover
        )
    }

    @Test func aWeakMatchFillsOnlyTheGapsTheProviderLeavesOpen() async throws {
        let bed = try await aufbau()
        let ohneAnbieterCover = film(cover: nil, rating: nil)

        let ergebnis = await felder(bed, ohneAnbieterCover, providerPlot: nil)

        // Der Anbieter zeigt auf dieser Bühne nichts: TMDB füllt Text, Jahr, Genre, Wertung, Szenenbild.
        #expect(ergebnis.overviewText == Self.tmdbText)
        #expect(ergebnis.yearText == "1999")
        #expect(ergebnis.genreText == "Science-Fiction")
        #expect(ergebnis.ratingText == "7.4")
        #expect(ergebnis.backdropURL == Self.tmdbSzene)
        #expect(
            HeroStageFields.posterURL(for: ohneAnbieterCover, provider: nil, store: bed.speicher)?.absoluteString
                == Self.tmdbPoster
        )
    }

    /// Eine Bühnenfolie, deren Titel in keiner Reihe steht (Kartenspeicher leer),
    /// zeigt die Wertung aus derselben TMDB-Zeile wie Bild, Jahr und Genre.
    @Test func theRatingComesFromTheSameRowWithoutACardLookup() async throws {
        let bed = try await aufbau()
        let ergebnis = await HeroStageFields.resolve(
            for: film(id: 603), store: bed.speicher, provider: HeroProviderValues()
        )

        #expect(ergebnis.ratingText == "7.4")
        #expect(ergebnis.yearText == "1999")
    }

    // MARK: - Nachgeladene Anbieterwerte

    private static let anbieterSzene = "https://anbieter.example/szene.jpg"
    private static let anbieterWerte = HeroProviderValues(
        plot: anbieterText, yearText: "2001", genreText: "Anbieter-Genre", backdropURL: anbieterSzene
    )

    /// Vertrauenswürdig: TMDB vor den Anbieterwerten — auch vor dem Anbieter-Querbild.
    @Test func trustedTMDBBeatsLateProviderValues() async throws {
        let bed = try await aufbau()
        let ergebnis = await felder(bed, film(id: 603), provider: Self.anbieterWerte)

        #expect(ergebnis.backdropURL == Self.tmdbSzene)
        #expect(ergebnis.yearText == "1999")
        #expect(ergebnis.genreText == "Science-Fiction")
        #expect(ergebnis.overviewText == Self.tmdbText)
    }

    /// Schwach: die Anbieterwerte gehen vor, egal ob sie vor oder nach dem TMDB-Treffer eintrafen.
    @Test func aWeakMatchLetsProviderValuesWin() async throws {
        let bed = try await aufbau()
        let ergebnis = await felder(bed, film(), provider: Self.anbieterWerte)

        #expect(ergebnis.isWeakMatch)
        #expect(ergebnis.backdropURL == Self.anbieterSzene, "Ein gleichnamiges Werk verdrängt kein Anbieter-Querbild.")
        #expect(ergebnis.yearText == "2001")
        #expect(ergebnis.genreText == "Anbieter-Genre")
        #expect(ergebnis.overviewText == Self.anbieterText)
    }

    /// Plan 5.1: TMDB in Inhaltssprache → Anbieter → TMDB englisch. Fehlt der deutsche TMDB-Text, schlägt
    /// bei deutscher Inhaltssprache der Anbietertext den englischen TMDB-Text.
    @Test func theProviderTextBeatsTheEnglishTMDBFallback() async throws {
        let englisch = "English TMDB text"
        let bed = try await aufbau(plotDeu: nil, plotEng: englisch)
        let ergebnis = await felder(bed, film(id: 603), providerPlot: Self.anbieterText)

        switch MetadataContentLanguage.current {
        case .german: #expect(ergebnis.overviewText == Self.anbieterText)
        case .english: #expect(ergebnis.overviewText == englisch, "Englisch ist dort die Inhaltssprache.")
        }
    }

    // MARK: - Ohne TMDB-Zeile und Injektionsfall

    @Test func withoutAStoredRowTheProviderValuesRemain() async throws {
        let bed = try await aufbau(mitZeile: false)
        let karte = film(id: 603)

        let ergebnis = await felder(bed, karte, providerPlot: Self.anbieterText)

        #expect(ergebnis.ratingText == "6.1")
        #expect(ergebnis.overviewText == Self.anbieterText)
        #expect(ergebnis.backdropURL == nil)
        #expect(ergebnis.genreText == nil)
        #expect(ergebnis.yearText == nil)
    }

    /// **Injektionsfall** (früher „die Bühne bleibt am geschlossenen Tor"): Eine eingespeiste geschlossene
    /// Policy verbirgt Szenenbild und TMDB-Texte der Bühne weiter. Die Vorgabe des Speichers ist offen
    /// (`aTrustedMatchShowsTMDBInEveryField`).
    @Test func anInjectedClosedPolicyHidesTheBackdropAndTheTMDBTexts() async throws {
        let bed = try await aufbau(policy: { EnrichmentPolicy(enrichmentEnabled: false) })
        let karte = film(id: 603)

        let ergebnis = await felder(bed, karte, providerPlot: nil)

        #expect(ergebnis.backdropURL == nil)
        #expect(ergebnis.overviewText == nil)
        #expect(ergebnis.genreText == nil)
        #expect(ergebnis.yearText == nil)
    }

    // MARK: - Vorgabe des Speichers

    @Test func theFactoryDefaultOfTheStoreIsTheOpenPolicy() async throws {
        let bed = try await aufbau()
        #expect(bed.speicher.policy() == .standard)
    }

    // MARK: - Jugendschutz (Plan 11)

    /// **Ein gesperrter Katalogeintrag mit passender, bereits gespeicherter TMDB-Zeile erreicht die Bühne
    /// nicht.** Die Kandidaten der Bühne kommen aus derselben Seitenlesung wie in `heroCandidatePage`
    /// (`channels(… locks:)`), das Urteil fällt dort nach Kategorie und Eintrag — die TMDB-Zeile (hier mit
    /// Szenenbild, harmloser Wertung und Text) ist eine Anzeige und nie ein Sperrkriterium. Was die Lesung
    /// nicht liefert, bekommt auch keine Felder.
    @Test func aLockedEntryWithAStoredTMDBRowNeverBecomesAStageCandidate() async throws {
        let bed = try await aufbau()
        let generation = UUID()
        let meta = CachedSourceMeta(sourceID: Self.quelle, lastRefreshedAt: Date())
        meta.setActiveChannelGeneration(generation, for: .vod)
        bed.container.mainContext.insert(meta)
        bed.container.mainContext.insert(CachedChannelGroup(
            sourceID: Self.quelle, kind: .vod, groupTitle: "Privat", channelCount: 1,
            generation: generation, adultChannelCount: 1
        ))
        bed.container.mainContext.insert(CachedChannelGroup(
            sourceID: Self.quelle, kind: .vod, groupTitle: "Kino", channelCount: 1, generation: generation
        ))
        // Beide tragen den Namen der gespeicherten TMDB-Zeile („The Matrix").
        for (id, gruppe) in [("privat", "Privat"), ("kino", "Kino")] {
            bed.container.mainContext.insert(CachedChannel(
                streamID: id, name: "The Matrix", logoURL: Self.anbieterCover, groupTitle: gruppe,
                kind: .vod, sourceID: Self.quelle, generation: generation
            ))
        }
        try bed.container.mainContext.save()
        let repository = ChannelCacheRepository.make(modelContainer: bed.container)
        let gesperrt = ContentLockSnapshot.enforced(ContentLockList()!)

        let privat = try await repository.channels(
            sourceID: Self.quelle, kind: .vod, groupTitle: "Privat", limit: 20, sort: .discoverRail, locks: gesperrt
        )
        let kino = try await repository.channels(
            sourceID: Self.quelle, kind: .vod, groupTitle: "Kino", limit: 20, sort: .discoverRail, locks: gesperrt
        )

        #expect(privat.isEmpty, "Die erkannte Erwachsenen-Kategorie liefert keinen Bühnen-Kandidaten.")
        #expect(kino.map(\.streamID) == ["kino"], "Gegenprobe: die harmlose Kategorie ist lesbar.")
        // Die TMDB-Zeile lag die ganze Zeit vor — sie hat nichts freigegeben.
        let identitaet = try #require(EnrichmentIdentity(title: "The Matrix", mediaType: .movie))
        #expect(await bed.speicher.cachedMatch(for: identitaet) != nil)
    }

    // MARK: - Beschreibung vom Anbieter bis ins Textfeld der Folie (B-898 R3b)

    /// **Apple TV: Die Folie trägt die Beschreibung in beiden Darstellungen.** Ein Titel ohne TMDB-Zeile, dessen
    /// Beschreibung nur vom Anbieter kommt: Von den Anbieterwerten des Aufbaus (`HeroProviderValues(channel:plan:…)`,
    /// dieselbe Stelle wie `buildHeroSlides`) bis zum gefüllten Textfeld (`overviewText`) der Folie — Daten, nicht Pixel.
    @Test(arguments: [ArtworkPresentationStyle.poster, .backdrop])
    func theTVStageCarriesTheProviderDescriptionInBothPresentations(style: ArtworkPresentationStyle) async throws {
        let bed = try await aufbau(mitZeile: false)
        let karte = film()
        let plan = HomeStageBuildPlan.tv(style: style)

        let werte = HeroProviderValues(channel: karte, plan: plan, backdropURL: nil)
        let ergebnis = await felder(bed, karte, provider: werte)

        #expect(werte.plot == Self.anbieterText)
        #expect(ergebnis.overviewText == Self.anbieterText)
    }

    /// Gegenprobe: Auf iPhone und iPad trägt die Bühne die Beschreibung in keinem Aufbau (B-974).
    @Test func theProviderDescriptionIsNeverCarriedOnPhoneAndPad() async throws {
        let bed = try await aufbau(mitZeile: false)
        let karte = film()
        func overview(_ plan: HomeStageBuildPlan) async -> String? {
            await felder(bed, karte, provider: HeroProviderValues(channel: karte, plan: plan, backdropURL: nil)).overviewText
        }
        #expect(await overview(.make(choice: .poster, arrangement: .poster)) == nil)
        #expect(await overview(.make(choice: .backdrop, arrangement: .scene)) == nil)
        #expect(await overview(.make(choice: .poster, arrangement: .split)) == nil)
        #expect(await overview(.make(choice: .automatic, arrangement: .scene)) == nil)
    }
}

/// Die übrigen Angaben des Infoblocks (B-974): Laufzeit, Altersfreigabe und Wertungen nach den Regeln der Detailseite.
extension HeroStageFieldsHostedTests {
    private func speichereReicheAngaben(_ bed: Aufbau) async throws {
        try await TMDBTitleStore.make(modelContainer: bed.container).storeRichDetail(
            TMDBRichDetail(
                cast: [], director: nil, writers: [], runtimeMinutes: 136, ageRating: "16", ageRatingRegion: "DE"
            ),
            tmdbID: 603, mediaType: .movie, sourceID: nil, fetchedAt: Date()
        )
    }

    @Test func runtimeAndAgeRatingComeFromTheStoredDetails() async throws {
        let bed = try await aufbau()
        let ohne = await felder(bed, film(id: 603), provider: HeroProviderValues(runtimeSeconds: 7_200))
        #expect(ohne.runtimeMinutes == 120, "Ohne reiche Angaben gilt die Laufzeit des Anbieters.")
        #expect(ohne.ageRatingText == nil)

        try await speichereReicheAngaben(bed)
        let sicher = await felder(bed, film(id: 603), provider: HeroProviderValues(runtimeSeconds: 7_200))
        #expect(sicher.runtimeMinutes == 136 && sicher.ageRatingText == "FSK 16")
        #expect(sicher.ratingText == "7.4" && sicher.ratingOrigin == .tmdb)

        let schwach = await felder(bed, film(), provider: HeroProviderValues(runtimeSeconds: 7_200))
        #expect(schwach.isWeakMatch && schwach.runtimeMinutes == 120, "Schwach: der Anbieter geht vor.")
    }

    /// Fremdwertungen gelten nur unter der Schlüsselgeneration, unter der sie gelesen wurden — die eine
    /// Prüfstelle der Anzeige, gleich auf welchem Weg die Folie veröffentlicht wurde.
    @Test func externalRatingsShowOnlyUnderTheGenerationTheyWereReadIn() {
        var slide = HomeContent.HeroSlide(
            id: "a", content: .movie(film(id: 603)),
            item: CatalogItem(title: "T", year: "", genre: "", kind: .film, gradientTop: .gray, gradientBottom: .black)
        )
        slide.ratingText = "7.4"
        slide.ratingOrigin = .tmdb
        slide.externalRatings = ExternalRatings(rottenTomatoes: 87)
        slide.externalRatingsGeneration = 3
        #expect(slide.stageRatings(currentGeneration: 3).map(\.id) == ["rating", "rottenTomatoes"])
        #expect(slide.stageRatings(currentGeneration: 4).map(\.id) == ["rating"], "nach dem Trennen nur die eigene Wertung")
        slide.externalRatingsGeneration = nil
        #expect(slide.stageRatings(currentGeneration: 3).map(\.id) == ["rating"])
    }

    /// Ohne Treffer bleibt die Laufzeit des Anbieters; ein unplausibel kurzer Wert zählt wie auf der Detailseite nicht.
    @Test func withoutAMatchOnlyAPlausibleProviderRuntimeIsShown() async throws {
        let bed = try await aufbau(mitZeile: false)
        #expect(await felder(bed, film(), provider: HeroProviderValues(runtimeSeconds: 5_400)).runtimeMinutes == 90)
        #expect(await felder(bed, film(), provider: HeroProviderValues(runtimeSeconds: 60)).runtimeMinutes == nil)
    }
}

/// Der Titel der Bühne ist der der Detailseite (B-975).
@MainActor
@Suite struct HeroStageTitleHostedTests {
    /// Eine gespeicherte Zeile mit frei wählbaren Titeln in der Inhaltssprache.
    private func titelBett(uebersetzt: String?, original: String) async throws -> RailArtworkStore {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let ablage = TMDBTitleStore.make(modelContainer: container)
        try await ablage.store(
            TMDBTitleDetails(
                tmdbID: 7, mediaType: .movie, year: 2024, matchedTitle: uebersetzt, matchedOriginalTitle: original,
                hasFullDetails: true, artworkLanguage: MetadataContentLanguage.current.rawValue
            ),
            searchKey: try #require(EnrichmentIdentity(title: "The Count", mediaType: .movie)).searchKey
        )
        return RailArtworkStore(loader: TMDBHostedFake().makeLoader(container: container, store: ablage))
    }

    private func graf(id: Int?) -> CachedChannel {
        CachedChannel(streamID: "graf", name: "EN - The Count", kind: .vod, sourceID: UUID(), providerTMDBID: id)
    }

    @Test(arguments: [("Der Graf" as String?, "Der Graf"), (nil, "The Count")])
    func stageAndDetailShowTheSameTitle(uebersetzt: String?, erwartet: String) async throws {
        let speicher = try await titelBett(uebersetzt: uebersetzt, original: "Le Comte")
        let karte = graf(id: 7)
        let identitaet = try #require(EnrichmentIdentity(channel: karte))
        let match = try #require(await speicher.cachedMatch(for: identitaet))

        let buehne = await HeroStageFields.resolve(for: karte, store: speicher, provider: HeroProviderValues())
        // Der Panel-Titel weicht ab und darf die Detailseite nicht von der Bühne trennen.
        let detail = MovieDetailDisplay(
            itemTitle: karte.name, fallbackLogoURL: nil,
            metadata: ItemMetadata(
                title: "Le Comte", posterURL: nil, plot: nil, year: nil, rating: nil, genre: nil,
                durationSeconds: nil, tmdbID: nil
            ),
            match: match, rich: nil, contentLanguage: .current
        )

        #expect(buehne.title == erwartet)
        #expect(detail.heroTitle == erwartet)
    }

    /// Die Katalogliste kennt keine Kennung: Erst die Anbieterangaben belegen die Zuordnung, wie auf der Detailseite.
    @Test func providerDetailsProveTheMatchForTheStageTitle() async throws {
        let speicher = try await titelBett(uebersetzt: "Der Graf", original: "Le Comte")
        let karte = graf(id: nil)

        let ohne = await HeroStageFields.resolve(for: karte, store: speicher, provider: HeroProviderValues())
        let kennung = await HeroStageFields.resolve(for: karte, store: speicher, provider: HeroProviderValues(tmdbID: 7))
        let jahr = await HeroStageFields.resolve(for: karte, store: speicher, provider: HeroProviderValues(year: 2024))

        #expect(ohne.title == "The Count")
        #expect(kennung.title == "Der Graf")
        #expect(jahr.title == "Der Graf")
    }

    /// B-972: Was die Detailseite vom Anbieter bekam, liegt lokal. Die Bühne liest es beim Aufbau — Film und Xtream-Serie,
    /// auch abgelaufen; fremde Einträge und M3U haben nichts.
    @Test func theStoredProviderIdentityIsReadForMoviesAndSeries() async throws {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let quelle = Source(kind: .xtream, displayName: "Test", credentialRef: UUID())
        container.mainContext.insert(quelle)
        try container.mainContext.save()
        try await ProviderDetailCache.make(modelContainer: container).store(
            ItemMetadata(
                title: "x", posterURL: nil, plot: "Text", year: 2024, rating: nil, genre: nil, durationSeconds: 60, tmdbID: 7
            ),
            sourceID: quelle.id, streamID: "film", fetchedAt: .distantPast
        )
        try await SeriesEpisodeListCache.make(modelContainer: container).store(
            XtreamSeriesInfo(
                info: XtreamSeriesDetail(
                    name: "s", cover: nil, plot: nil, cast: nil, genre: nil, categoryID: nil, tmdbID: 9, rating: nil,
                    releaseDate: "2011", backdropPath: []
                ),
                seasons: nil, episodesBySeasonNumber: [:]
            ),
            sourceID: quelle.id, seriesID: "serie", fetchedAt: .distantPast
        )
        func gelesen(_ kind: ChannelKind, _ stream: String, quelle id: UUID?) async -> HeroProviderValues {
            await HeroProviderValues.storedIdentity(kind: kind, sourceID: id, streamID: stream, container: container)
        }
        #expect(await gelesen(.vod, "film", quelle: quelle.id) == HeroProviderValues(tmdbID: 7, year: 2024, detailTitle: "x"))
        #expect(await gelesen(.series, "serie", quelle: quelle.id) == HeroProviderValues(tmdbID: 9, year: 2011, detailTitle: "s"))
        #expect(await gelesen(.vod, "serie", quelle: quelle.id) == HeroProviderValues())
        #expect(await gelesen(.vod, "film", quelle: UUID()) == HeroProviderValues())
    }

    /// Zwei Werke mit demselben Katalognamen: Ohne Kennung entscheidet das Anbieterjahr, auch wenn die Zeile des anderen
    /// Werks jünger ist — für Film und Xtream-Serie, und auch unter einem abweichenden Anbieternamen.
    @Test(arguments: [ChannelKind.vod, .series], ["Dune", "Le Dune"])
    func theProviderYearChoosesBetweenWorksOfTheSameName(art: ChannelKind, anbietername: String) async throws {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let ablage = TMDBTitleStore.make(modelContainer: container)
        let medium: TitleMediaType = art == .vod ? .movie : .tv
        for (id, jahr, titel, vor) in [(1, 2021, "Neu", 100.0), (2, 1984, "Alt", 1.0)] {
            try await ablage.store(
                TMDBTitleDetails(
                    tmdbID: id, mediaType: medium, posterURL: nil, plotDeu: nil, plotEng: nil, genre: nil, year: jahr, rating: nil,
                    voteCount: 0, matchedTitle: titel, hasFullDetails: true, artworkLanguage: MetadataContentLanguage.current.rawValue
                ),
                searchKey: try #require(TitleSearchKey.make(title: anbietername, mediaType: medium, year: jahr)),
                alternateSearchKey: try #require(TitleSearchKey.make(title: "Dune", mediaType: medium, year: nil)),
                fetchedAt: Date(timeIntervalSinceNow: -vor)
            )
        }
        let speicher = RailArtworkStore(loader: TMDBHostedFake().makeLoader(container: container, store: ablage))
        let karte = CachedChannel(streamID: "d", name: "Dune", kind: art, sourceID: UUID())
        for (jahr, titel) in [(2021, "Neu"), (1984, "Alt")] {
            let felder = await HeroStageFields.resolve(
                for: karte, store: speicher, provider: HeroProviderValues(year: jahr, detailTitle: anbietername)
            )
            #expect(felder.title == titel)
        }
    }

    /// Eine abgelaufene Zeile ordnet zu, aber ihre Angaben holt der Abruf neu.
    @Test func anExpiredRowOnlyProvidesTheIdentity() {
        let angaben = ItemMetadata(
            title: "x", posterURL: nil, plot: "Text", year: 2024, rating: nil, genre: "Drama", durationSeconds: 60, tmdbID: 7
        )
        func werte(_ frisch: Bool) -> HeroProviderValues {
            var werte = HeroProviderValues()
            werte.adopt(stored: ProviderDetailEntry(metadata: angaben, isFresh: frisch, hasCredits: true, backdropChecked: true))
            return werte
        }
        #expect(werte(false) == HeroProviderValues(tmdbID: 7, year: 2024, detailTitle: "x"))
        #expect(werte(true).yearText == "2024" && werte(true).runtimeSeconds == 60 && werte(true).genreText == "Drama")
    }

    /// Widersprechen sich Listen- und Anbieterkennung, gilt die des Anbieters (wie auf der Detailseite). Solange ihre
    /// Zeile fehlt, liefert die fremde Zeile keinen Titel und verdrängt keine Anbieterangaben.
    @Test func aRowOfAnotherWorkNeverNamesTheStage() async throws {
        let speicher = try await titelBett(uebersetzt: "Der Graf", original: "Le Comte")

        let ergebnis = await HeroStageFields.resolve(
            for: graf(id: 7), store: speicher, provider: HeroProviderValues(yearText: "1999", tmdbID: 8, year: 1999)
        )

        #expect(ergebnis.title == "The Count")
        #expect(ergebnis.isWeakMatch && ergebnis.yearText == "1999")
    }

    /// Der Titel einer besuchten Detailseite gilt genau für diesen Katalogeintrag — auch bei gleichem Namen, in jeder
    /// Reihenfolge der Besuche.
    @Test(arguments: [false, true])
    func aVisitedDetailTitleBelongsToItsCatalogEntry(umgekehrt: Bool) async throws {
        let speicher = try await titelBett(uebersetzt: "Der Graf", original: "Le Comte")
        let quelle = UUID()
        func eintrag(_ stream: String, name: String = "The Count", kind: ChannelKind = .vod) -> CachedChannel {
            CachedChannel(streamID: stream, name: name, kind: kind, sourceID: quelle)
        }
        let besuche = [(eintrag("1"), "Der Graf"), (eintrag("2"), "Graf Zahl"), (eintrag("1", kind: .series), "Serie")]
        for (kanal, titel) in umgekehrt ? besuche.reversed() : besuche {
            speicher.noteDetailTitle(titel, showing: nil, for: CatalogEntryKey(channel: kanal), generation: 0)
        }

        for (kanal, titel) in besuche { #expect(speicher.detailTitle(for: kanal) == titel) }
        #expect(speicher.detailTitle(for: eintrag("3")) == nil)
        #expect(speicher.detailTitle(for: eintrag("1", name: "Anderer Film")) == nil)
    }

    /// Ein Import kann die Zuordnung bei gleichem Namen und gleicher Kennung korrigieren: Der gemerkte Titel gilt nicht
    /// mehr, und ein verspäteter Lauf aus dem alten Stand setzt ihn nicht erneut.
    @Test func anImportInvalidatesTheVisitedTitleAndRejectsALateWriter() async throws {
        let speicher = try await titelBett(uebersetzt: "Der Graf", original: "Le Comte")
        let karte = graf(id: 7)
        let eintrag = CatalogEntryKey(channel: karte)
        let alterStand = eintrag.catalogGeneration
        speicher.noteDetailTitle("Alter Titel", showing: nil, for: eintrag, generation: alterStand)
        #expect(speicher.detailTitle(for: karte) == "Alter Titel")

        DetailCatalogGeneration.shared.bump(sourceID: try #require(eintrag.sourceID))
        #expect(speicher.detailTitle(for: karte) == nil)
        speicher.noteDetailTitle("Alter Titel", showing: nil, for: eintrag, generation: alterStand)
        #expect(speicher.detailTitle(for: karte) == nil)

        speicher.noteDetailTitle("Neuer Titel", showing: nil, for: eintrag, generation: eintrag.catalogGeneration)
        #expect(speicher.detailTitle(for: karte) == "Neuer Titel")
    }

    /// Dasselbe für das M3U-Serienverzeichnis: gleicher Name, andere Gruppe ist ein anderer Eintrag.
    @Test func m3uSeriesWithTheSameNameKeepTheirOwnKey() {
        let quelle = UUID()
        func serie(_ gruppe: String) -> CatalogEntryKey {
            CatalogEntryKey(series: CachedSeriesSnapshot(
                sourceID: quelle, groupTitle: gruppe, seriesKey: "dark", displayTitle: "Dark", logoURL: nil, episodeCount: 1
            ))
        }
        #expect(serie("DE") != serie("EN"))
        #expect(serie("DE") == serie("DE"))
    }
}

#if DEBUG
/// B-975: Der Rücklauf der M3U-Serienseite gegen einen Import während des Ladens.
@Suite(.serialized) @MainActor struct M3USeriesVisitedTitleHostedTests: M3UVersionWorld {
    let sourceSnapshot = SourceSnapshot(
        id: UUID(), kind: .m3uURL, displayName: "Test", credentialRef: UUID(), createdAt: Date()
    )

    /// Der Lauf hängt **vor** der Auflösung (Folgenliste), der Import hebt den Katalogstand: Der alte Lauf hinterlegt
    /// keinen Titel. Ein neuer Lauf hinterlegt ihn unter dem neuen Stand.
    @Test func aLoadStartedBeforeAnImportLeavesNoTitle() async throws {
        try await withDebugGate(true) {
            let script = M3ULoadScript()
            for key in ["a", "x"] { script.set(episodes(key, seasons: [1: 1]), for: dirRef(key)) }
            let reader = DirectoryDeckReader()
            provideDirectory(reader, keys: ["a", "x"])
            script.hold(dirRef("a"), true)
            let hosted = try hostM3U(reader: reader, script: script)
            hosted.probe.recordsOnly = true
            let titles = hosted.artwork.sharedArtworkStore
            let entry = CatalogEntryKey(series: dirRow("a"))
            await settleLong { script.calls.contains("a") }

            DetailCatalogGeneration.shared.bump(sourceID: sourceSnapshot.id)
            script.release(dirRef("a"))
            await settleLong { hosted.probe.acks(.tmdbRun) > 0 }
            #expect(hosted.probe.acks(.tmdbRun) > 0, "der alte Lauf ist zu Ende")
            #expect(titles.detailTitles[entry] == nil)

            hosted.navigator.series = dirRow("x")
            await settleLong { shownKey(hosted) == "x" && page(hosted)?.phase == .loaded }
            hosted.navigator.series = dirRow("a")
            await settleLong { titles.detailTitles[entry] != nil }
            #expect(titles.detailTitles[entry] == VisitedDetailTitle(
                title: "Serie a", tmdb: nil, catalogGeneration: entry.catalogGeneration
            ))
            await hosted.close()
        }
    }
}
#endif
