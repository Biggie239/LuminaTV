import Foundation
import SwiftData
import SwiftUI
import Testing
import IPTVDesignSystem
import IPTVMetadata
import IPTVModels
import IPTVProviders
import IPTVSync
@testable import IPTVPlayer_iOS

/// **Die sichtbare Ausgabe der Serien-Detailseiten** (B-902 PR 5c, Plan 6): Anbieter- und TMDB-Daten widersprechen
/// sich absichtlich, und geprüft wird, was `SeriesDetailDisplay` — der eine Wert, den iOS, tvOS und die Info-Seite
/// lesen — daraus macht, für Xtream und M3U, jeweils vertrauenswürdig und schwach. Dazu der Folgentext nach Güte, die
/// Jugendschutz-Grenze und die Download-Regeln (Plakat nach Güte, Folgentitel, fertige Downloads).
///
/// Vertrauenswürdig entsteht über die Anbieter-Kennung (Xtream) beziehungsweise ein Jahr im Titel (M3U), schwach
/// ohne beides. Der TMDB-Titel der schwachen Fälle steht in Großbuchstaben, damit er sich vom Anbieter-Titel
/// unterscheidet, obwohl die Suche (ohne Beachtung der Groß-/Kleinschreibung) ihn findet.
@Suite struct SeriesDetailVisibleOutputHostedTests {
    typealias Visits = SeriesEnrichmentFlowHostedTests.SeriesVisits

    private let providerLogo = "https://provider.example/logo.jpg"
    private let providerScene = "https://provider.example/b.jpg"
    private let tmdbPoster = "https://image.tmdb.org/t/p/w500/tmdb.jpg"
    private let tmdbBackdrop = "https://image.tmdb.org/t/p/w1280/tmdb.jpg"

    private func source(_ kind: SourceKind = .xtream) -> SourceSnapshot {
        SourceSnapshot(id: UUID(), kind: kind, displayName: "Test", credentialRef: UUID(), createdAt: Date())
    }

    @MainActor
    private func xtream(_ outcome: SeriesEnrichmentFlow.Outcome, info: XtreamSeriesInfo, title: String) -> SeriesDetailDisplay {
        SeriesDetailDisplay.xtream(
            seriesTitle: title, logoURL: providerLogo, info: info,
            tmdb: SeriesTMDBState.resolved(match: outcome.match, rich: outcome.rich), contentLanguage: .german
        )
    }

    private func playlistSeries(_ title: String, group: String? = "Serien") -> CachedSeriesSnapshot {
        CachedSeriesSnapshot(
            sourceID: UUID(), groupTitle: group, seriesKey: "bb", displayTitle: title, logoURL: providerLogo,
            episodeCount: 5, plot: "Playlist-Text"
        )
    }

    /// Der M3U-Ablauf einer Serie: Identität ist der Verzeichnisname; kein Panel, kein Jahr, keine Kennung.
    @MainActor
    private func playlistOutcome(_ series: CachedSeriesSnapshot, visits: Visits) async throws -> SeriesEnrichmentFlow.Outcome {
        try await SeriesEnrichmentFlow(
            store: visits.store, makeAccess: { [fake = visits.fake] in fake.access }, rejectionMemo: nil,
            catalogTitle: series.displayTitle, detailTitle: nil, detailYear: nil, providerTMDBID: nil,
            sourceID: series.sourceID, contentLanguage: .german
        ).run(held: nil)
    }

    // MARK: - Xtream

    /// Vertrauenswürdig (Kennung stimmt): TMDB gewinnt jedes Feld, der Anbieter bleibt nur Rückfall.
    @Test @MainActor func aTrustedXtreamMatchShowsTMDBValuesOverTheProvider() async throws {
        let visits = try Visits(
            fake: TMDBHostedFake(SeriesEnrichmentFlowHostedTests.tmdbSeries(name: "Serie TMDB-Titel")), source: source(),
            info: SeriesEnrichmentFlowHostedTests.panel(name: "Anbieter-Serie", tmdbID: 1_396, year: 2_011),
            catalogTitle: "Anbieter-Serie HD"
        )

        let outcome = try await visits.open()
        let shown = xtream(outcome, info: visits.info, title: "Anbieter-Serie HD")
        let fields = shown.fields

        #expect(outcome.match?.quality == .trusted)
        #expect(shown.title == "Serie TMDB-Titel" && shown.heroTitle == "Serie TMDB-Titel")
        #expect(fields.poster == tmdbPoster)
        #expect(shown.heroBackdropURL(isUnavailable: { _ in false }) == tmdbBackdrop)
        #expect(fields.plot == "TMDB-Text")
        #expect(fields.year == 2_008)
        #expect(fields.genre == "Drama")
        #expect(fields.runtimeMinutes == 136)
        #expect(fields.cast.map(\.name) == ["Alice Darsteller", "Bob Darsteller"])
        #expect(fields.cast.allSatisfy { $0.profileURL != nil }, "Besetzung mit Bild")
        #expect(fields.director == "Dora Regie" && fields.writer == "Willi Buch" && shown.writers == ["Willi Buch"])
        #expect(shown.ratingText == "8.9")
        #expect(fields.ageRatingText == "FSK 16")
    }

    /// Schwach (keine Kennung, kein Jahr): der Anbieter gewinnt jedes Feld, TMDB füllt nur Lücken — der Titel kommt
    /// nie von TMDB.
    @Test @MainActor func aWeakXtreamMatchKeepsProviderValuesAndOnlyFillsGaps() async throws {
        let visits = try Visits(
            fake: TMDBHostedFake(SeriesEnrichmentFlowHostedTests.tmdbSeries(id: 200, name: "WEAK SHOW", year: 2_010)),
            source: source(), info: SeriesEnrichmentFlowHostedTests.panel(name: "Weak Show", tmdbID: nil, year: nil),
            catalogTitle: "Weak Show"
        )

        let outcome = try await visits.open()
        let shown = xtream(outcome, info: visits.info, title: "Weak Show")
        let fields = shown.fields

        #expect(outcome.match?.quality == .weak)
        #expect(shown.title == "Weak Show", "Eine schwache Zuordnung liefert nie den TMDB-Titel.")
        #expect(fields.poster == providerLogo)
        #expect(shown.heroBackdropURL(isUnavailable: { _ in false }) == providerScene)
        #expect(fields.plot == "Anbietertext" && fields.genre == "Anbietergenre")
        #expect(fields.cast.map(\.name) == ["Anbieter Eins", "Anbieter Zwei"])
        #expect(shown.ratingText == "5.0")
        #expect(fields.year == 2_010, "Lücke: das Panel kennt kein Jahr, TMDB füllt es.")
        #expect(fields.runtimeMinutes == 136 && fields.writer == "Willi Buch" && fields.director == "Dora Regie",
                "Lücken: Laufzeit, Drehbuch und Regie hat der Anbieter nicht.")
        #expect(fields.ageRatingText == "FSK 16", "Die FSK hat keinen Anbieter-Gegenwert.")
    }

    /// Totes Vorzugsbild: Das Bild der anderen Quelle rückt nach — in beiden Gütestufen.
    @Test @MainActor func aDeadPreferredImageFallsBackToTheOtherSource() async throws {
        let trusted = try await Visits(
            fake: TMDBHostedFake(SeriesEnrichmentFlowHostedTests.tmdbSeries()), source: source(),
            info: SeriesEnrichmentFlowHostedTests.panel(name: "Anbieter-Serie")
        ).open()
        let weakVisits = try Visits(
            fake: TMDBHostedFake(SeriesEnrichmentFlowHostedTests.tmdbSeries(id: 200, name: "WEAK SHOW")), source: source(),
            info: SeriesEnrichmentFlowHostedTests.panel(name: "Weak Show", tmdbID: nil, year: nil), catalogTitle: "Weak Show"
        )
        let weak = try await weakVisits.open()

        let trustedShown = xtream(trusted, info: SeriesEnrichmentFlowHostedTests.panel(name: "Anbieter-Serie"), title: "Anbieter-Serie")
        let weakShown = xtream(weak, info: weakVisits.info, title: "Weak Show")

        #expect(trustedShown.heroBackdropURL(isUnavailable: { $0 == tmdbBackdrop }) == providerScene,
                "Vertrauenswürdig: totes TMDB-Szenenbild → Anbieter-Querbild.")
        #expect(weakShown.heroBackdropURL(isUnavailable: { $0 == providerScene }) == tmdbBackdrop,
                "Schwach: totes Anbieter-Querbild → TMDB-Szenenbild.")
        #expect(weakShown.posterURL(isUnavailable: { $0 == providerLogo }) == tmdbPoster,
                "Schwach und das Anbieter-Cover ist tot: das TMDB-Plakat rückt nach.")
    }

    // MARK: - M3U

    /// M3U mit Jahr im Titel: vertrauenswürdig, TMDB gewinnt gegen Playlist-Text; der TMDB-Titel ersetzt den Namen
    /// mit Jahr.
    @Test @MainActor func aTrustedPlaylistMatchShowsTMDBValuesOverThePlaylist() async throws {
        let visits = try Visits(fake: TMDBHostedFake(SeriesEnrichmentFlowHostedTests.tmdbSeries()), source: source(.m3uURL))
        let series = playlistSeries("Breaking Bad (2008)")

        let outcome = try await playlistOutcome(series, visits: visits)
        let shown = SeriesDetailDisplay.m3u(
            series: series, tmdb: SeriesTMDBState.resolved(match: outcome.match, rich: outcome.rich), contentLanguage: .german
        )

        #expect(outcome.match?.quality == .trusted)
        #expect(shown.title == "Breaking Bad", "TMDB-Titel statt des Playlist-Namens mit Jahr.")
        #expect(shown.fields.plot == "TMDB-Text" && shown.fields.genre == "Drama")
        #expect(shown.fields.poster == tmdbPoster && shown.posterCandidates == [tmdbPoster, providerLogo])
        #expect(shown.heroBackdropURL(isUnavailable: { _ in false }) == tmdbBackdrop)
        #expect(shown.fields.cast.map(\.name) == ["Alice Darsteller", "Bob Darsteller"])
        #expect(shown.ratingText == "8.9" && shown.fields.ageRatingText == "FSK 16")
    }

    /// M3U ohne Jahr: schwach — der Playlist-Text bleibt, TMDB füllt Genre, Besetzung und Wertung. Das
    /// Verzeichnis-Logo ist ein Platzhalter (oft ein Folgenbild), kein Cover: Es steht **nie** vor TMDB.
    @Test @MainActor func aWeakPlaylistMatchKeepsThePlaylistTextAndFillsGaps() async throws {
        let visits = try Visits(
            fake: TMDBHostedFake(SeriesEnrichmentFlowHostedTests.tmdbSeries(name: "BREAKING BAD")), source: source(.m3uURL)
        )
        let series = playlistSeries("Breaking Bad")

        let outcome = try await playlistOutcome(series, visits: visits)
        let shown = SeriesDetailDisplay.m3u(
            series: series, tmdb: SeriesTMDBState.resolved(match: outcome.match, rich: outcome.rich), contentLanguage: .german
        )

        #expect(outcome.match?.quality == .weak)
        #expect(shown.title == "Breaking Bad", "Schwach: nie der TMDB-Titel.")
        #expect(shown.fields.plot == "Playlist-Text")
        #expect(shown.posterURL(isUnavailable: { _ in false }) == tmdbPoster, "Das Platzhalter-Logo steht nicht vor TMDB.")
        #expect(shown.posterURL(isUnavailable: { $0 == tmdbPoster }) == providerLogo, "Tot: das Logo rückt als Letztes nach.")
        #expect(shown.fields.genre == "Drama")
        #expect(shown.fields.cast.map(\.name) == ["Alice Darsteller", "Bob Darsteller"])
        #expect(shown.ratingText == "8.9")
    }

    // MARK: - tvOS-Werte und Altersfreigabe

    /// Die Werte, die an `TVSeriesDetailLayout` und `TVSeriesInfoModel` gehen, kommen aus **derselben** Auswertung
    /// wie auf iOS: bereinigter Titel, Wertungstext, Drehbuchliste, Altersfreigabe, Besetzung.
    @Test @MainActor func theTVValuesComeFromTheSameEvaluationAsTheIOSValues() async throws {
        let visits = try Visits(
            fake: TMDBHostedFake(SeriesEnrichmentFlowHostedTests.tmdbSeries(name: "DE - Serie TMDB-Titel")), source: source(),
            info: SeriesEnrichmentFlowHostedTests.panel(name: "Anbieter-Serie"), catalogTitle: "Anbieter-Serie HD"
        )
        let outcome = try await visits.open()

        let shown = xtream(outcome, info: visits.info, title: "Anbieter-Serie HD")

        #expect(shown.heroTitle == DetailHeroTitle.display(shown.title))
        #expect(shown.heroTitle == "Serie TMDB-Titel", "Der bereinigte Titel wie im iOS-Hero (ohne Sprachpräfix).")
        #expect(shown.ratingText == PosterRatingBadge.text(for: shown.fields.rating))
        #expect(shown.writers == ["Willi Buch"] && shown.fields.ageRatingText == "FSK 16")
        #expect(shown.fields.cast.count == 2 && shown.fields.director == "Dora Regie")
    }

    /// Altersfreigabe: DE als „FSK 16“, die US-Ersatzeinstufung einer Serie roh („TV-MA“).
    @Test @MainActor func theAgeRatingShowsFSKForGermanyAndTheRawValueForTheUSFallback() {
        let match = TMDBMatch(
            details: TMDBTitleDetails(
                tmdbID: 1, mediaType: .tv, matchedTitle: "S", hasFullDetails: true,
                artworkLanguage: MetadataContentLanguage.german.rawValue
            ),
            quality: .weak
        )
        func shown(_ rating: String, region: String) -> String? {
            let rich = TMDBRichDetail(
                cast: [], director: nil, writers: [], runtimeMinutes: nil, ageRating: rating, ageRatingRegion: region
            )
            return SeriesDetailDisplay.xtream(
                seriesTitle: "S", logoURL: nil, info: nil, tmdb: SeriesTMDBState(match: match, rich: rich),
                contentLanguage: .german
            ).fields.ageRatingText
        }

        #expect(shown("16", region: "DE") == "FSK 16")
        #expect(shown("TV-MA", region: "US") == "TV-MA", "Eine US-Einstufung sieht nicht wie eine FSK aus.")
    }

    // MARK: - Folgentext nach Güte

    /// Der Anbietertext einer Folge gegen den TMDB-Text, Xtream und M3U, vertrauenswürdig und schwach: vertrauenswürdig
    /// gewinnt TMDB, schwach der Anbieter (TMDB füllt nur die Lücke). Der Folgentitel bleibt TMDB, sonst „Folge N“ — der
    /// Playlist-Name erscheint nie.
    @Test @MainActor func theEpisodeTextFollowsTheMatchQualityForXtreamAndPlaylist() async throws {
        let trustedXtream = try Visits(
            fake: TMDBHostedFake(SeriesEnrichmentFlowHostedTests.tmdbSeries()), source: source(),
            info: SeriesEnrichmentFlowHostedTests.panel(name: "Anbieter-Serie"), catalogTitle: "Anbieter-Serie HD"
        )
        let weakXtream = try Visits(
            fake: TMDBHostedFake(SeriesEnrichmentFlowHostedTests.tmdbSeries(id: 200, name: "WEAK SHOW")), source: source(),
            info: SeriesEnrichmentFlowHostedTests.panel(name: "Weak Show", tmdbID: nil, year: nil), catalogTitle: "Weak Show"
        )
        let trustedList = try Visits(fake: TMDBHostedFake(SeriesEnrichmentFlowHostedTests.tmdbSeries()), source: source(.m3uURL))
        let weakList = try Visits(
            fake: TMDBHostedFake(SeriesEnrichmentFlowHostedTests.tmdbSeries(name: "BREAKING BAD")), source: source(.m3uURL)
        )
        let trustedXtreamQuality = try #require(try await trustedXtream.open().match?.quality)
        let weakXtreamQuality = try #require(try await weakXtream.open().match?.quality)
        let trustedListOutcome = try await playlistOutcome(playlistSeries("Breaking Bad (2008)"), visits: trustedList)
        let weakListOutcome = try await playlistOutcome(playlistSeries("Breaking Bad"), visits: weakList)
        let qualities: [(String, TMDBMatchQuality)] = [
            ("Xtream vertrauenswürdig", trustedXtreamQuality),
            ("Xtream schwach", weakXtreamQuality),
            ("M3U vertrauenswürdig", try #require(trustedListOutcome.match?.quality)),
            ("M3U schwach", try #require(weakListOutcome.match?.quality)),
        ]
        let plots = [
            SeasonEpisodePlot(seasonNumber: 1, episodeNumber: 1, title: "Pilot", plot: "TMDB-Folgentext"),
            SeasonEpisodePlot(seasonNumber: 1, episodeNumber: 2, title: nil, plot: nil, fallbackPlot: "TMDB english"),
        ]
        let index = SeriesEpisodePlots(tmdbID: 1_396, index: EpisodePlotIndex(plots, season: 1)).index(for: 1_396)

        for (label, quality) in qualities {
            let withProvider = index.displayPlot(
                forEpisode: 1, inSeason: 1, providerText: "Anbieter-Folgentext", contentLanguage: .german, quality: quality
            )
            let withoutProvider = index.displayPlot(
                forEpisode: 1, inSeason: 1, providerText: nil, contentLanguage: .german, quality: quality
            )
            let gap = index.displayPlot(
                forEpisode: 2, inSeason: 1, providerText: "Anbieter-Folgentext", contentLanguage: .german, quality: quality
            )

            #expect(withProvider == (quality == .trusted ? "TMDB-Folgentext" : "Anbieter-Folgentext"), "\(label)")
            #expect(withoutProvider == "TMDB-Folgentext", "\(label): TMDB füllt die Lücke.")
            #expect(gap == "Anbieter-Folgentext", "\(label): Anbieter vor dem englischen Rückfall.")
            #expect(index.title(forEpisode: 1, inSeason: 1) == "Pilot" && index.title(forEpisode: 2, inSeason: 1) == nil, "\(label)")
        }
        #expect(qualities.map(\.1) == [.trusted, .weak, .trusted, .weak])
    }
}

// MARK: - Jugendschutz

extension SeriesDetailVisibleOutputHostedTests {
    private struct SeriesPasscodeAuthenticator: DeviceOwnerAuthenticating {
        func isDevicePasscodeSet() async -> Bool { true }
        func authenticate(reason: String) async -> DeviceOwnerAuthenticationResult { .unavailable }
    }

    private final class AccessCounter: @unchecked Sendable {
        private let lock = NSLock()
        private var value = 0
        var count: Int { lock.withLock { value } }
        func increment() { lock.withLock { value += 1 } }
    }

    private func settle() async {
        for _ in 0..<40 {
            try? await Task.sleep(for: .milliseconds(50))
            await Task.yield()
        }
    }

    @MainActor
    private func lockedModel() async throws -> ParentalControlModel {
        let model = ParentalControlModel(
            store: InMemoryParentalControlStore(), authenticator: SeriesPasscodeAuthenticator(), isOffered: true
        )
        await model.load()
        let pin = try #require(ParentalPIN("1234"))
        #expect(await model.beginNewPIN(pin, purpose: .setUp) == .ready)
        #expect(await model.confirmNewPIN(pin) == .saved)
        model.appEnteredBackground()
        return model
    }

    @MainActor
    private func host<Screen: View>(
        _ screen: Screen, model: ParentalControlModel, container: ModelContainer
    ) -> UIWindow {
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 400, height: 800))
        window.rootViewController = UIHostingController(rootView: screen
            .environment(model)
            .environment(ArtworkLoaderProvider(container: container))
            .environment(DetailMetadataStore(catalogGeneration: DetailCatalogGeneration()))
            .modelContainer(container))
        window.makeKeyAndVisible()
        window.rootViewController?.view.layoutIfNeeded()
        return window
    }

    /// Gesperrt (Kategorie unter Jugendschutz): hinter dem Tor entsteht weder ein Zugang noch ein Abruf noch ein
    /// TMDB-Titel — die echte Xtream-Seite wird gehostet, ihre Zugangsfabrik zählt jeden Aufruf mit.
    @Test @MainActor func aLockedXtreamSeriesMakesNoTransportCallAndShowsNoTMDBTitle() async throws {
        let fake = TMDBHostedFake(SeriesEnrichmentFlowHostedTests.tmdbSeries(name: "Gesperrte Serie"))
        let accessRequests = AccessCounter()
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let lockedSource = source()
        container.mainContext.insert(CachedChannel(
            streamID: "7", name: "Gesperrte Serie", groupTitle: "XXX Series", kind: .series, sourceID: lockedSource.id
        ))
        container.mainContext.insert(CachedChannelGroup(
            sourceID: lockedSource.id, kind: .series, groupTitle: "XXX Series", channelCount: 10, adultChannelCount: 0
        ))
        try container.mainContext.save()
        let screen = SeriesDetailScreen(
            seriesStreamID: "7", seriesTitle: "Gesperrte Serie", seriesLogoURL: nil, source: lockedSource,
            makeTMDBAccess: { [fake] in
                accessRequests.increment()
                return fake.access
            }
        )

        let window = host(screen, model: try await lockedModel(), container: container)
        defer { HostedWindowTeardown.abandonIfOpen(window, retaining: [container]) }
        await settle()

        #expect(accessRequests.count == 0, "Kein Zugang, also kein Transportaufruf.")
        #expect(fake.requestCount == 0)
        let known = await TMDBEnrichment.cachedMatch(
            for: try #require(EnrichmentIdentity(title: "Gesperrte Serie", mediaType: .tv)),
            store: TMDBTitleStore.make(modelContainer: container)
        )
        #expect(known == nil, "Es wurde nichts gelesen oder gespeichert — kein TMDB-Titel kann sichtbar sein.")
        await HostedWindowTeardown.close(window, retaining: [container])
    }

    /// Dasselbe für die M3U-Seite (Sperre über die Kategorie des Verzeichniseintrags).
    @Test @MainActor func aLockedPlaylistSeriesMakesNoTransportCallAndShowsNoTMDBTitle() async throws {
        let fake = TMDBHostedFake(SeriesEnrichmentFlowHostedTests.tmdbSeries(name: "Gesperrte Serie"))
        let accessRequests = AccessCounter()
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let lockedSource = source(.m3uURL)
        container.mainContext.insert(CachedChannelGroup(
            sourceID: lockedSource.id, kind: .series, groupTitle: "XXX Series", channelCount: 10, adultChannelCount: 0
        ))
        try container.mainContext.save()
        let series = CachedSeriesSnapshot(
            sourceID: lockedSource.id, groupTitle: "XXX Series", seriesKey: "gs", displayTitle: "Gesperrte Serie",
            logoURL: nil, episodeCount: 3
        )
        let screen = M3USeriesDetailScreen(
            series: series, source: lockedSource,
            makeTMDBAccess: { [fake] in
                accessRequests.increment()
                return fake.access
            }
        )

        let window = host(screen, model: try await lockedModel(), container: container)
        defer { HostedWindowTeardown.abandonIfOpen(window, retaining: [container]) }
        await settle()

        #expect(accessRequests.count == 0 && fake.requestCount == 0)
        let known = await TMDBEnrichment.cachedMatch(
            for: try #require(EnrichmentIdentity(title: "Gesperrte Serie", mediaType: .tv)),
            store: TMDBTitleStore.make(modelContainer: container)
        )
        #expect(known == nil)
        await HostedWindowTeardown.close(window, retaining: [container])
    }

    /// Nach der Freigabe: Die Anzeige zeigt den TMDB-Titel, **Wiedergabe, Download und Identität behalten den
    /// Anbieter-Titel** des Katalogeintrags.
    @Test @MainActor func afterUnlockTheDisplayShowsTheTMDBTitleWhileIdentityAndDownloadKeepTheProviderTitle() async throws {
        let catalogSource = source()
        let visits = try Visits(
            fake: TMDBHostedFake(SeriesEnrichmentFlowHostedTests.tmdbSeries(name: "Serie TMDB-Titel")), source: catalogSource,
            info: SeriesEnrichmentFlowHostedTests.panel(name: "Anbieter-Serie"), catalogTitle: "Anbieter-Serie HD"
        )
        let outcome = try await visits.open()
        let shown = xtream(outcome, info: visits.info, title: "Anbieter-Serie HD")
        let episode = PlayableItem(
            streamID: "55", title: SeriesDownloadSupport.downloadTitle(seriesTitle: "Anbieter-Serie HD", episodeTitle: "Pilot"),
            kind: .series, sourceID: catalogSource.id, seriesTitle: "Anbieter-Serie HD"
        )
        let seed = try #require(DownloadRequestSeed(item: episode, providerArtworkURL: providerLogo))
        let identity = try #require(EnrichmentIdentity(title: "Anbieter-Serie HD", mediaType: .tv, providerTMDBID: 1_396))

        #expect(shown.title == "Serie TMDB-Titel" && shown.title != "Anbieter-Serie HD")
        #expect(seed.episodeSeriesTitle == "Anbieter-Serie HD", "Die Serienidentität des Downloads bleibt der Anbieter-Titel.")
        #expect(!seed.displayTitle.contains("TMDB") && seed.displayTitle.contains("Pilot"))
        #expect(identity == EnrichmentIdentity(title: "Anbieter-Serie HD", mediaType: .tv, providerTMDBID: 1_396))
        #expect(!identity.searchKey.localizedCaseInsensitiveContains("TMDB"), "Die Identität kennt den TMDB-Titel nicht.")
    }
}
