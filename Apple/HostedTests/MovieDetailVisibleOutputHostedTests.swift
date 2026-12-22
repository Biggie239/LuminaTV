import Foundation
import SwiftData
import SwiftUI
import Testing
import IPTVMetadata
import IPTVModels
import IPTVSync
@testable import IPTVPlayer_iOS

/// **Die sichtbare Ausgabe der Film-Detailseite** (B-902 PR 5a, Plan 6): Anbieter- und TMDB-Daten
/// widersprechen sich absichtlich, und geprüft wird, was `MovieDetailDisplay` — der eine Wert, den iOS und
/// tvOS lesen — daraus macht. Dazu Anfragezähler (kalt/warm, Sprachwechsel) und die Jugendschutz-Grenze.
///
/// Vertrauenswürdig entsteht über die Anbieter-Kennung (Xtream) beziehungsweise ein Jahr im Titel (M3U),
/// schwach ohne beides. Zähltests: 1 / 2 / 3 Anfragen gelten für eine erfolgreiche kalte Auflösung.
@Suite struct MovieDetailVisibleOutputHostedTests {
    typealias Visits = DetailEnrichmentFlowHostedTests.MovieVisits

    private let providerLogo = "https://provider.example/logo.jpg"
    private let providerPoster = "https://provider.example/p.jpg"
    private let providerScene = "https://provider.example/b.jpg"

    private func source(_ kind: SourceKind = .xtream) -> SourceSnapshot {
        SourceSnapshot(id: UUID(), kind: kind, displayName: "Test", credentialRef: UUID(), createdAt: Date())
    }

    /// Ein TMDB-Titel mit deutschen und englischen Texten.
    private func tmdbTitle(id: Int = 169, name: String = "Matrix TMDB-Titel", year: Int = 1999) -> TMDBHostedFake.Title {
        var title = TMDBHostedFake.Title(id, name, file: "tmdb.jpg", year: year, rating: 8.7, votes: 5_000)
        title.genreDE = "Science-Fiction"
        title.genreEN = "Sci-Fi"
        title.overviewDE = "TMDB-Text"
        title.overviewEN = "TMDB text"
        title.englishName = "\(name) EN"
        return title
    }

    /// Anbieterwerte, die in **jedem** Feld von TMDB abweichen. Bei Suchfällen muss der Panel-Titel dem
    /// Suchnamen entsprechen (der Lookup sucht mit dem Panel-Titel, im Betrieb gleich dem Katalognamen).
    private func contradictingProvider(
        title: String = "Anbieter-Titel", tmdbID: Int?, year: Int?, scene: String? = "https://provider.example/b.jpg",
        poster: String? = "https://provider.example/p.jpg"
    ) -> ItemMetadata {
        ItemMetadata(
            title: title, posterURL: poster, plot: "Anbietertext", year: year, rating: "5.0",
            genre: "Anbietergenre", durationSeconds: 3_600, tmdbID: tmdbID,
            cast: "Anbieter Eins, Anbieter Zwei", director: "Anbieter Regie", providerBackdropURL: scene
        )
    }

    @MainActor
    private func display(
        _ outcome: MovieEnrichmentFlow.Outcome, itemTitle: String, language: MetadataContentLanguage = .german
    ) -> MovieDetailDisplay {
        MovieDetailDisplay(
            itemTitle: itemTitle, fallbackLogoURL: providerLogo, metadata: outcome.metadata,
            match: outcome.match, rich: outcome.rich, contentLanguage: language
        )
    }

    // MARK: - Xtream

    /// Vertrauenswürdig (Kennung stimmt): TMDB gewinnt jedes Feld, der Anbieter bleibt nur Rückfall.
    @Test @MainActor func aTrustedXtreamMatchShowsTMDBValuesOverTheProvider() async throws {
        let title = tmdbTitle()
        let fake = TMDBHostedFake(title)
        let visits = try Visits(
            fake: fake, source: source(), base: contradictingProvider(tmdbID: 169, year: 2_001), catalogTitle: "Die Matrix HD"
        )

        let outcome = try await visits.open()
        let shown = display(outcome, itemTitle: "Die Matrix HD")
        let fields = shown.fields

        #expect(outcome.match?.quality == .trusted)
        #expect(shown.title == "Matrix TMDB-Titel" && fields.title == "Matrix TMDB-Titel")
        #expect(fields.poster == title.posterURL)
        #expect(shown.heroBackdropURL(isUnavailable: { _ in false }) == title.backdropURL)
        #expect(fields.plot == "TMDB-Text")
        #expect(fields.year == 1_999)
        #expect(fields.genre == "Science-Fiction")
        #expect(fields.runtimeMinutes == 136)
        #expect(fields.cast.map(\.name) == ["Alice Darsteller", "Bob Darsteller"])
        #expect(fields.cast.allSatisfy { $0.profileURL != nil }, "Besetzung mit Bild")
        #expect(fields.director == "Dora Regie" && fields.writer == "Willi Buch")
        #expect(shown.ratingText == "8.7")
        #expect(fields.ageRatingText == "FSK 16")
    }

    /// Schwach (keine Kennung, kein Jahr): der Anbieter gewinnt jedes Feld, TMDB füllt nur Lücken — und der
    /// Titel kommt nie von TMDB.
    @Test @MainActor func aWeakXtreamMatchKeepsProviderValuesAndOnlyFillsGaps() async throws {
        let title = tmdbTitle(id: 200, name: "Weak Match")
        let fake = TMDBHostedFake(title)
        let visits = try Visits(
            fake: fake, source: source(), base: contradictingProvider(title: "Weak Match", tmdbID: nil, year: nil), catalogTitle: "Weak Match"
        )

        let outcome = try await visits.open()
        let shown = display(outcome, itemTitle: "Weak Match")
        let fields = shown.fields

        #expect(outcome.match?.quality == .weak)
        #expect(shown.title == "Weak Match", "Eine schwache Zuordnung liefert nie den TMDB-Titel; es bleibt der Anbieter-Titel.")
        #expect(fields.poster == providerPoster)
        #expect(shown.heroBackdropURL(isUnavailable: { _ in false }) == providerScene)
        #expect(fields.plot == "Anbietertext")
        #expect(fields.genre == "Anbietergenre")
        #expect(fields.runtimeMinutes == 60)
        #expect(fields.cast.map(\.name) == ["Anbieter Eins", "Anbieter Zwei"])
        #expect(fields.director == "Anbieter Regie")
        #expect(shown.ratingText == "5.0")
        #expect(fields.year == 1_999, "Lücke: der Anbieter kennt kein Jahr, TMDB füllt es.")
        #expect(fields.writer == "Willi Buch", "Lücke: Drehbuch hat keinen Anbieter-Gegenwert.")
        #expect(fields.ageRatingText == "FSK 16", "Die FSK hat keinen Anbieter-Gegenwert.")
    }

    // MARK: - M3U

    @MainActor
    private func playlistFlow(
        _ visits: Visits, title: String, hasKey: Bool = true
    ) -> MovieEnrichmentFlow {
        MovieEnrichmentFlow(
            base: PlaylistMovieMetadataProvider(title: title, plot: "Playlist-Text"),
            store: visits.store, makeAccess: { [fake = visits.fake] in hasKey ? fake.access : nil },
            rejectionMemo: nil, catalogTitle: title, streamID: "1", source: visits.source, contentLanguage: .german
        )
    }

    /// M3U mit Jahr im Titel: vertrauenswürdig, TMDB gewinnt gegen Playlist-Text und Logo.
    @Test @MainActor func aTrustedPlaylistMatchShowsTMDBValuesOverThePlaylist() async throws {
        let title = tmdbTitle(id: 169, name: "The Matrix")
        let visits = try Visits(fake: TMDBHostedFake(title), source: source(.m3uURL))

        let outcome = try await playlistFlow(visits, title: "The Matrix (1999)").run(held: nil, onBase: { _, _ in })
        let shown = display(outcome, itemTitle: "The Matrix (1999)")

        #expect(outcome.match?.quality == .trusted)
        #expect(shown.title == "The Matrix", "TMDB-Titel statt des Playlist-Namens mit Jahr.")
        #expect(shown.fields.plot == "TMDB-Text")
        #expect(shown.fields.poster == title.posterURL)
        #expect(shown.heroBackdropURL(isUnavailable: { _ in false }) == title.backdropURL)
        #expect(shown.fields.genre == "Science-Fiction")
        #expect(shown.fields.cast.map(\.name) == ["Alice Darsteller", "Bob Darsteller"])
        #expect(shown.ratingText == "8.7")
    }

    /// M3U ohne Jahr: schwach — Playlist-Text und -Logo bleiben, TMDB füllt Genre, Besetzung und Wertung.
    @Test @MainActor func aWeakPlaylistMatchKeepsThePlaylistValuesAndFillsGaps() async throws {
        let title = tmdbTitle(id: 169, name: "The Matrix")
        let visits = try Visits(fake: TMDBHostedFake(title), source: source(.m3uURL))

        let outcome = try await playlistFlow(visits, title: "The Matrix").run(held: nil, onBase: { _, _ in })
        let shown = display(outcome, itemTitle: "The Matrix")

        #expect(outcome.match?.quality == .weak)
        #expect(shown.fields.plot == "Playlist-Text")
        #expect(shown.fields.poster == providerLogo)
        #expect(shown.heroBackdropURL(isUnavailable: { _ in false }) == title.backdropURL, "Kein Anbieter-Szenenbild: TMDB füllt.")
        #expect(shown.fields.genre == "Science-Fiction")
        #expect(shown.fields.cast.map(\.name) == ["Alice Darsteller", "Bob Darsteller"])
        #expect(shown.ratingText == "8.7")
    }

    // MARK: - tvOS-Werte

    /// Die Werte, die an `TVMovieDetailLayout` gehen, kommen aus **derselben** Auswertung wie auf iOS
    /// (`MovieDetailDisplay`): bereinigter Titel, Wertungstext, Drehbuchliste, Altersfreigabe.
    @Test @MainActor func theTVValuesComeFromTheSameEvaluationAsTheIOSValues() async throws {
        let fake = TMDBHostedFake(tmdbTitle())
        let visits = try Visits(
            fake: fake, source: source(), base: contradictingProvider(tmdbID: 169, year: 2_001), catalogTitle: "Die Matrix HD"
        )

        let outcome = try await visits.open()
        let shown = display(outcome, itemTitle: "Die Matrix HD")

        #expect(shown.heroTitle == DetailHeroTitle.display(shown.title))
        #expect(shown.heroTitle == "Matrix TMDB-Titel")
        #expect(shown.ratingText == PosterRatingBadge.text(for: shown.fields.rating))
        #expect(shown.writers == ["Willi Buch"])
        #expect(shown.fields.ageRatingText == "FSK 16")
        #expect(shown.fields.cast.count == 2 && shown.fields.runtimeMinutes == 136)
    }

    // MARK: - Anfragen

    /// Kalt mit Kennung 1, warm 0; ohne Kennung 2; zurückgewiesene Kennung 3 und die Seite teilt das
    /// Gedächtnis mit den Kacheln.
    @Test @MainActor func requestCountsColdWarmAndRejected() async throws {
        // Mit Kennung: ein Detailabruf.
        let withID = TMDBHostedFake(tmdbTitle())
        let idVisits = try Visits(
            fake: withID, source: source(), base: contradictingProvider(tmdbID: 169, year: 1_999), catalogTitle: "Die Matrix HD"
        )
        try await idVisits.open()
        let coldWithID = withID.requestCount
        try await idVisits.open()

        // Ohne Kennung: Suche plus Detailabruf.
        let byName = TMDBHostedFake(tmdbTitle(name: "Matrix Name"))
        let nameVisits = try Visits(
            fake: byName, source: source(), base: contradictingProvider(title: "Matrix Name", tmdbID: nil, year: 1_999), catalogTitle: "Matrix Name"
        )
        try await nameVisits.open()

        // Zurückgewiesene Kennung: 404 auf die Nummer, danach Suche und Detailabruf.
        let rejecting = TMDBHostedFake(tmdbTitle(name: "Matrix Name"))
        let rejectVisits = try Visits(
            fake: rejecting, source: source(), base: contradictingProvider(title: "Matrix Name", tmdbID: 999, year: 1_999), catalogTitle: "Matrix Name"
        )
        let memo = rejecting.makeLoader(container: rejectVisits.container, store: rejectVisits.store)
        let rejected = try await rejectVisits.open(memo: memo)
        let identity = try #require(EnrichmentIdentity(title: "Matrix Name", mediaType: .movie, providerTMDBID: 999))
        let effective = await memo.effectiveIdentity(identity)

        #expect(coldWithID == 1, "Kalt mit Kennung: ein Abruf.")
        #expect(withID.requestCount == coldWithID, "Warm (Sitzung): 0.")
        #expect(byName.requestCount == 2, "Ohne Kennung: Suche plus Detailabruf.")
        #expect(rejecting.requestCount == 3, "Zurückgewiesen: 404, Suche, Detailabruf.")
        #expect(rejected.match?.details.tmdbID == 169)
        #expect(effective.providerTMDBID == nil, "Die Kachel kennt die zurückgewiesene Kennung jetzt auch.")
    }

    /// Dieselbe Sitzung deutsch, dann englisch: Titel, Genre und Beschreibung folgen der Sprache, der
    /// Wechsel kostet genau einen Abruf, und der deutsche Stand liegt unverändert in der Sitzung.
    @Test @MainActor func aLanguageSwitchWithTheSameSessionRefetchesOnceAndShowsEnglish() async throws {
        let fake = TMDBHostedFake(tmdbTitle())
        let visits = try Visits(
            fake: fake, source: source(), base: contradictingProvider(tmdbID: 169, year: 1_999), catalogTitle: "Die Matrix HD"
        )

        let german = try await visits.open(language: .german)
        let afterGerman = fake.requestCount
        let english = try await visits.open(language: .english)
        let afterEnglish = fake.requestCount
        try await visits.open(language: .english)
        let backToGerman = try await visits.open(language: .german)

        let germanShown = display(german, itemTitle: "Die Matrix HD", language: .german)
        let englishShown = display(english, itemTitle: "Die Matrix HD", language: .english)
        #expect(germanShown.title == "Matrix TMDB-Titel")
        #expect(germanShown.fields.genre == "Science-Fiction" && germanShown.fields.plot == "TMDB-Text")
        #expect(englishShown.title == "Matrix TMDB-Titel EN")
        #expect(englishShown.fields.genre == "Sci-Fi" && englishShown.fields.plot == "TMDB text")
        #expect(afterEnglish - afterGerman == 1, "Der Sprachwechsel kostet genau einen Abruf.")
        #expect(fake.requestCount == afterEnglish, "Englisch warm und der deutsche Stand aus der Sitzung: 0.")
        #expect(display(backToGerman, itemTitle: "Die Matrix HD", language: .german).title == "Matrix TMDB-Titel")
    }

}

// MARK: - Jugendschutz und Identität

extension MovieDetailVisibleOutputHostedTests {
    private struct PasscodeAuthenticator: DeviceOwnerAuthenticating {
        func isDevicePasscodeSet() async -> Bool { true }
        func authenticate(reason: String) async -> DeviceOwnerAuthenticationResult { .unavailable }
    }

    private func settle() async {
        for _ in 0..<40 {
            try? await Task.sleep(for: .milliseconds(50))
            await Task.yield()
        }
    }

    /// Gesperrt (Kategorie unter Jugendschutz): hinter dem Tor entsteht weder ein Abruf noch ein TMDB-Titel —
    /// die echte Seite wird gehostet, ihre Zugangsfabrik zählt jeden Aufruf mit.
    @Test @MainActor func aLockedMovieMakesNoTransportCallAndShowsNoTMDBTitle() async throws {
        let fake = TMDBHostedFake(tmdbTitle(name: "Gesperrter Film"))
        let accessRequests = Counter()
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let lockedSource = source(.m3uURL)
        container.mainContext.insert(CachedChannel(
            streamID: "7", name: "Gesperrter Film", groupTitle: "XXX Movies", kind: .vod, sourceID: lockedSource.id
        ))
        container.mainContext.insert(CachedChannelGroup(
            sourceID: lockedSource.id, kind: .vod, groupTitle: "XXX Movies", channelCount: 10, adultChannelCount: 0
        ))
        try container.mainContext.save()
        let store = InMemoryParentalControlStore()
        let model = ParentalControlModel(store: store, authenticator: PasscodeAuthenticator(), isOffered: true)
        await model.load()
        #expect(await model.setUpPINForTests("1234") == .saved)
        model.appEnteredBackground()
        let item = PlayableItem(streamID: "7", title: "Gesperrter Film", kind: .vod, sourceID: lockedSource.id)
        let screen = MovieDetailScreen(
            item: item, fallbackLogoURL: nil, source: lockedSource,
            makeTMDBAccess: { [fake] in
                accessRequests.increment()
                return fake.access
            }
        )
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 400, height: 800))
        window.rootViewController = UIHostingController(rootView: screen
            .environment(model)
            .environment(ArtworkLoaderProvider(container: container))
            .environment(DetailMetadataStore(catalogGeneration: DetailCatalogGeneration()))
            .modelContainer(container))
        window.makeKeyAndVisible()
        defer { HostedWindowTeardown.abandonIfOpen(window, retaining: [container]) }
        window.rootViewController?.view.layoutIfNeeded()

        await settle()

        #expect(accessRequests.count == 0, "Kein Zugang, also kein Transportaufruf.")
        #expect(fake.requestCount == 0)
        let known = await TMDBEnrichment.cachedMatch(
            for: try #require(EnrichmentIdentity(title: "Gesperrter Film", mediaType: .movie)),
            store: TMDBTitleStore.make(modelContainer: container)
        )
        #expect(known == nil, "Es wurde nichts gelesen oder gespeichert.")
        await HostedWindowTeardown.close(window, retaining: [container])
    }

    private final class Counter: @unchecked Sendable {
        private let lock = NSLock()
        private var value = 0
        var count: Int { lock.withLock { value } }
        func increment() { lock.withLock { value += 1 } }
    }

    /// Nach der Freigabe: Die Anzeige zeigt den TMDB-Titel, **Wiedergabe, Download und Identität behalten den
    /// Anbieter-Titel** des Katalogeintrags.
    @Test @MainActor func afterUnlockTheDisplayShowsTheTMDBTitleWhilePlaybackAndDownloadKeepTheProviderTitle() async throws {
        let fake = TMDBHostedFake(tmdbTitle())
        let catalogSource = source()
        let visits = try Visits(
            fake: fake, source: catalogSource, base: contradictingProvider(tmdbID: 169, year: 1_999),
            catalogTitle: "Die Matrix HD"
        )
        let item = PlayableItem(
            streamID: "1", title: "Die Matrix HD", kind: .vod, sourceID: catalogSource.id, logoURL: providerLogo
        )

        let outcome = try await visits.open()
        let shown = display(outcome, itemTitle: item.title)
        let seed = try #require(DownloadRequestSeed(item: item, providerArtworkURL: item.logoURL))
        let identity = try #require(
            EnrichmentIdentity(title: item.title, mediaType: .movie, providerTMDBID: outcome.metadata.tmdbID)
        )

        #expect(shown.title == "Matrix TMDB-Titel")
        #expect(shown.title != item.title)
        #expect(PlayableItem.preferredPlaybackItem(onlineItem: item, download: nil).title == "Die Matrix HD")
        #expect(seed.displayTitle == "Die Matrix HD" && seed.request(allowsCellular: false).displayTitle == "Die Matrix HD")
        #expect(identity == EnrichmentIdentity(title: "Die Matrix HD", mediaType: .movie, providerTMDBID: 169))
        #expect(!identity.searchKey.localizedCaseInsensitiveContains("TMDB"), "Die Identität kennt den TMDB-Titel nicht.")
    }
}

private extension ParentalControlModel {
    /// Richtet die PIN über den echten Weg ein (zweimal eingeben) — wie in den Jugendschutz-Tests.
    func setUpPINForTests(_ digits: String) async -> ParentalSetupOutcome {
        guard let pin = ParentalPIN(digits), await beginNewPIN(pin, purpose: .setUp) == .ready else {
            return .notAllowed
        }
        return await confirmNewPIN(pin)
    }
}

// MARK: - Katalogkennung: Rückfall, Rückweisung und tote Nummer

extension MovieDetailVisibleOutputHostedTests {
    /// Katalogkennung vorhanden, Panel ohne Kennung und ohne Jahr: ein Vollabruf über die Kennung (kein
    /// Suchen), vertrauenswürdig, TMDB-Titel sichtbar. Danach eine in der Sitzung gemerkte Rückweisung: Die
    /// Kennung entfällt vor dem Lookup (Suche statt Direktabruf).
    @Test @MainActor func theCatalogIDIsUsedWhenThePanelHasNone() async throws {
        let fake = TMDBHostedFake(tmdbTitle(name: "Matrix TMDB-Titel"))
        let visits = try Visits(
            fake: fake, source: source(), base: contradictingProvider(title: "Matrix TMDB-Titel", tmdbID: nil, year: nil),
            catalogTitle: "Matrix TMDB-Titel", catalogTMDBID: 169
        )

        let outcome = try await visits.open()

        #expect(fake.requestCount == 1, "Ein Vollabruf über die Katalogkennung, keine Suche.")
        #expect(fake.searchQueries.isEmpty)
        #expect(outcome.match?.quality == .trusted)
        #expect(display(outcome, itemTitle: "Matrix TMDB-Titel").title == "Matrix TMDB-Titel")

        // Gemerkte Rückweisung: dieselbe Kennung wird nicht noch einmal gefragt.
        let rejectedFake = TMDBHostedFake(tmdbTitle(name: "Matrix TMDB-Titel"))
        let rejectedVisits = try Visits(
            fake: rejectedFake, source: source(),
            base: contradictingProvider(title: "Matrix TMDB-Titel", tmdbID: nil, year: nil),
            catalogTitle: "Matrix TMDB-Titel", catalogTMDBID: 169
        )
        let memo = rejectedFake.makeLoader(container: rejectedVisits.container, store: rejectedVisits.store)
        let key = try #require(EnrichmentIdentity(title: "Matrix TMDB-Titel", mediaType: .movie, providerTMDBID: 169)?.providerKey)
        await memo.noteRejectedProviderKey(key)

        try await rejectedVisits.open(memo: memo)

        #expect(rejectedFake.paths.first == "/3/search/movie", "Zuerst die Suche: die zurückgewiesene Kennung entfällt.")
        #expect(!rejectedFake.paths.contains("/3/movie/169") || rejectedFake.paths.firstIndex(of: "/3/movie/169") != 0)
    }

    /// Gespeicherte Teilzeile unter der Kennung, 404 auf ihren Vollabruf, leere Suche: ein bestätigter
    /// Fehltreffer. Die Anbieterfelder bleiben sichtbar, genau zwei Anfragen, kein Treffer mit der toten Nummer.
    @Test @MainActor func aDeadStoredRowIsNotShownAgainAfterAnEmptySearch() async throws {
        let fake = TMDBHostedFake(.init(7, "Etwas anderes"))
        let visits = try Visits(
            fake: fake, source: source(), base: contradictingProvider(tmdbID: 169, year: 1_999), catalogTitle: "Die Matrix HD"
        )
        try await visits.store.store(TMDBTitleDetails(
            tmdbID: 169, mediaType: .movie, posterURL: "https://image.tmdb.org/t/p/w500/tot.jpg",
            matchedTitle: "Tote Zeile", hasFullDetails: false, artworkLanguage: MetadataContentLanguage.german.rawValue
        ))

        let outcome = try await visits.open()
        let shown = display(outcome, itemTitle: "Die Matrix HD")

        #expect(fake.requestCount == 2, "404 auf den Vollabruf, dann die leere Suche.")
        #expect(outcome.match == nil, "Die verworfene Nummer erscheint nicht wieder.")
        #expect(shown.title == "Die Matrix HD" && shown.fields.plot == "Anbietertext" && shown.fields.poster == providerPoster)
    }

    // MARK: Bildwahl

    /// Totes Vorzugsbild: Das Szenenbild der anderen Quelle rückt nach — in beiden Gütestufen.
    @Test @MainActor func aDeadPreferredSceneFallsBackToTheOtherSource() async throws {
        let title = tmdbTitle()
        let trusted = try await Visits(
            fake: TMDBHostedFake(title), source: source(), base: contradictingProvider(tmdbID: 169, year: 1_999),
            catalogTitle: "Die Matrix HD"
        ).open()
        let weakTitle = tmdbTitle(id: 200, name: "Weak Match")
        let weak = try await Visits(
            fake: TMDBHostedFake(weakTitle), source: source(),
            base: contradictingProvider(title: "Weak Match", tmdbID: nil, year: nil), catalogTitle: "Weak Match"
        ).open()

        let trustedShown = display(trusted, itemTitle: "Die Matrix HD")
        let weakShown = display(weak, itemTitle: "Weak Match")

        #expect(trustedShown.heroBackdropURL(isUnavailable: { $0 == title.backdropURL }) == providerScene,
                "Vertrauenswürdig: totes TMDB-Szenenbild → Anbieter-Querbild.")
        #expect(weakShown.heroBackdropURL(isUnavailable: { $0 == self.providerScene }) == weakTitle.backdropURL,
                "Schwach: totes Anbieter-Querbild → TMDB-Szenenbild.")
    }

    /// Schwach und das Anbieterplakat ist tot: das TMDB-Plakat rückt nach (nicht das Kataloglogo).
    @Test @MainActor func aDeadProviderPosterFallsBackToTheTMDBPosterForAWeakMatch() async throws {
        let weakTitle = tmdbTitle(id: 200, name: "Weak Match")
        let weak = try await Visits(
            fake: TMDBHostedFake(weakTitle), source: source(),
            base: contradictingProvider(title: "Weak Match", tmdbID: nil, year: nil), catalogTitle: "Weak Match"
        ).open()

        let shown = display(weak, itemTitle: "Weak Match")

        #expect(shown.posterURL(isUnavailable: { $0 == self.providerPoster }) == weakTitle.posterURL)
    }

    /// Ohne jedes Szenenbild trägt das gültige Detailplakat die Hero-Fläche (nicht das Kataloglogo), und die
    /// Hochkantfläche bekommt nie ein Szenenbild.
    @Test @MainActor func aMovieWithoutAnySceneUsesTheChosenPosterForTheHero() async throws {
        var title = tmdbTitle()
        title.hasBackdrop = false
        let outcome = try await Visits(
            fake: TMDBHostedFake(title), source: source(),
            base: contradictingProvider(tmdbID: 169, year: 1_999, scene: nil), catalogTitle: "Die Matrix HD"
        ).open()

        let shown = display(outcome, itemTitle: "Die Matrix HD")

        #expect(shown.heroBackdropURL(isUnavailable: { _ in false }) == title.posterURL)
        #expect(shown.posterCandidates.allSatisfy { !$0.contains("w1280") }, "Plakat-Kandidaten enthalten kein Szenenbild.")
    }

    // MARK: Player-Kontext

    /// Der an den Player übergebene Kontext folgt derselben Verfügbarkeitswahl wie die Detailseite: Ein tot
    /// gemeldetes Vorzugsplakat (vertrauenswürdig: TMDB) ergibt das gültige Anbieterplakat — für die
    /// Hochkantfläche wie für die tvOS-Filminfo.
    @Test @MainActor func thePlayerContextSkipsADeadPreferredPoster() async throws {
        let title = tmdbTitle()
        let outcome = try await Visits(
            fake: TMDBHostedFake(title), source: source(), base: contradictingProvider(tmdbID: 169, year: 1_999),
            catalogTitle: "Die Matrix HD"
        ).open()
        let shown = display(outcome, itemTitle: "Die Matrix HD")

        let alive = shown.overlayContext(isUnavailable: { _ in false })
        let dead = shown.overlayContext(isUnavailable: { $0 == title.posterURL })

        #expect(alive.portraitPosterURL == title.posterURL && alive.posterURL == title.posterURL)
        #expect(dead.portraitPosterURL == providerPoster, "Totes TMDB-Plakat → Anbieterplakat statt der toten Adresse.")
        #expect(dead.posterURL == providerPoster)
        #expect(dead.categoryLabel == "Science-Fiction" && dead.summary == "TMDB-Text")
    }

    /// Ohne jedes verfügbare Plakat bleibt die Hochkantfläche leer (kein Querbild); die tvOS-Filminfo behält
    /// ihren Szenenbild-Rückfall.
    @Test @MainActor func theCoverFreePlayerContextKeepsTheSceneOnlyForTheWideSurface() async throws {
        var title = tmdbTitle()
        title.hasPoster = false
        let outcome = try await Visits(
            fake: TMDBHostedFake(title), source: source(),
            base: contradictingProvider(tmdbID: 169, year: 1_999, poster: nil), catalogTitle: "Die Matrix HD"
        ).open()
        let shown = MovieDetailDisplay(
            itemTitle: "Die Matrix HD", fallbackLogoURL: nil, metadata: outcome.metadata,
            match: outcome.match, rich: outcome.rich, contentLanguage: .german
        )

        let context = shown.overlayContext(isUnavailable: { _ in false })

        #expect(context.portraitPosterURL == nil, "Ein Querbild ersetzt in der Hochkantfläche kein fehlendes Plakat.")
        #expect(context.posterURL == title.backdropURL, "tvOS-Filminfo: Szenenbild als Rückfall.")
    }

    // MARK: Treffer und reiche Angaben sind ein Stand

    /// Wechselt der Treffer (erste lokale Lesung, Panel-Basis) zu einem **anderen gecachten Werk**, erscheinen
    /// Besetzung, Laufzeit und Altersfreigabe des vorigen Werks zu keinem Zeitpunkt — auch nicht, solange der
    /// endgültige Abruf noch aussteht. Dasselbe Werk behält seine reichen Angaben.
    @Test @MainActor func switchingToAnotherWorkNeverShowsThePreviousWorksRichDetail() async throws {
        let titleA = tmdbTitle(id: 169, name: "Werk A")
        var titleB = tmdbTitle(id: 200, name: "Werk B")
        titleB.rich = TMDBHostedFake.Rich(runtime: 99, cast: ["Zoe Fremd"], director: "Regie B", writer: "Buch B", certification: "12")
        let outcomeA = try await Visits(
            fake: TMDBHostedFake(titleA), source: source(), base: contradictingProvider(tmdbID: 169, year: 1_999),
            catalogTitle: "Werk A"
        ).open()
        let outcomeB = try await Visits(
            fake: TMDBHostedFake(titleB), source: source(), base: contradictingProvider(tmdbID: 200, year: 1_999),
            catalogTitle: "Werk B"
        ).open()
        let stateA = try #require(MovieTMDBState.resolved(match: outcomeA.match, rich: outcomeA.rich))

        // Vorläufiger Treffer B über dem Stand von A (der endgültige Abruf steht noch aus).
        let intermediate = try #require(MovieTMDBState.adopting(outcomeB.match, over: stateA))
        let shown = MovieDetailDisplay(
            itemTitle: "Werk B", fallbackLogoURL: providerLogo, metadata: nil,
            match: intermediate.match, rich: intermediate.rich, contentLanguage: .german
        )
        // Derselbe Treffer A behält seine Angaben.
        let sameWork = try #require(MovieTMDBState.adopting(outcomeA.match, over: stateA))

        #expect(intermediate.rich == nil, "Die reichen Angaben von A gehören nicht zu B.")
        #expect(shown.title == "Werk B")
        #expect(!shown.fields.cast.contains { $0.name == "Alice Darsteller" } && shown.fields.cast.isEmpty)
        #expect(shown.fields.ageRatingText == nil && shown.fields.runtimeMinutes == nil && shown.fields.director == nil)
        #expect(sameWork.rich == stateA.rich && sameWork.rich != nil)
        // Endgültig: B mit den eigenen Angaben.
        let finalState = try #require(MovieTMDBState.resolved(match: outcomeB.match, rich: outcomeB.rich))
        #expect(finalState.rich?.runtimeMinutes == 99 && finalState.rich?.ageRating == "12")
    }
}
