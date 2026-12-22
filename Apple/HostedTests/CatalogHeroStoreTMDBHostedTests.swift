import Foundation
import SwiftData
import Testing
@testable import IPTVMetadata
import IPTVModels
import IPTVSync
@testable import IPTVPlayer_iOS

/// B-902 PR 4b: Was der **Katalog-Kopf** sichtbar zeigt — Plakat, Text und Wertung an der Ausgabe des
/// Speichers, mit bewusst widersprüchlichen Daten (Anbieter sagt A, TMDB sagt B), je Güte der Zuordnung
/// (Plan 5.1/5.2). Die TMDB-Zeile liegt gespeichert vor; es gibt kein Netz. Trend-Felder bleiben am alten
/// Tor und sind hier nicht Thema (PR 6).
@Suite("CatalogHeroStore · TMDB (B-902 PR 4b)")
@MainActor
struct CatalogHeroStoreTMDBHostedTests {
    private let bed = HeroStoreBed()
    private static let anbieterCover = "https://anbieter.test/matrix.jpg"
    private static let tmdbPoster = "https://image.tmdb.org/t/p/w500/tmdb.jpg"
    private static let tmdbText = "Text von TMDB"

    /// Quelle mit einem Film „The Matrix" und gespeicherter TMDB-Zeile (1999, 7.4 bei 500 Stimmen).
    /// `kennung` belegt die Zuordnung (vertrauenswürdig); ohne bleibt sie schwach.
    private func katalog(
        kennung: Int?, cover: String? = anbieterCover, wertung: String? = "6.1", titel: String = "The Matrix"
    ) async throws -> (ModelContainer, UUID) {
        let container = try bed.makeContainer()
        let sourceID = UUID()
        try bed.insertSource(container, id: sourceID)
        let film = try bed.insertMovie(
            container, streamID: "matrix", name: "The Matrix", sourceID: sourceID, logoURL: cover
        )
        film.providerTMDBID = kennung
        film.providerRating = wertung
        try container.mainContext.save()
        let schluessel = try #require(EnrichmentIdentity(title: "The Matrix", mediaType: .movie)).searchKey
        try await TMDBTitleStore.make(modelContainer: container).store(
            TMDBTitleDetails(
                tmdbID: 603, mediaType: .movie, posterURL: Self.tmdbPoster,
                plotDeu: Self.tmdbText, plotEng: Self.tmdbText, genre: "Science-Fiction", year: 1999,
                rating: "7.4", voteCount: 500, matchedTitle: titel, hasFullDetails: true
            ),
            searchKey: schluessel
        )
        return (container, sourceID)
    }

    @Test func aTrustedMatchShowsTheTMDBPosterTextAndRating() async throws {
        let (container, sourceID) = try await katalog(kennung: 603)

        let erste = try #require(
            await bed.makeStore(container).slides(sourceID: sourceID, kind: .vod, hiddenGroupKeys: []).first
        )

        #expect(erste.posterURL == Self.tmdbPoster, "TMDB-Plakat vor dem lebenden Anbieter-Cover.")
        #expect(erste.ratingText == "7.4", "TMDB-Wertung vor der Anbieter-Wertung 6.1.")
        #expect(erste.overview == Self.tmdbText)
        #expect(erste.genreText == "Science-Fiction")
        #expect(erste.yearText == "1999")
    }

    /// B-975: Der Platz trägt den Titel der Detailseite — vertrauenswürdig den übersetzten, schwach den Katalognamen;
    /// nach einem Besuch den dort gezeigten, auch wenn der Platz schon gemerkt ist.
    @Test func theSlideCarriesTheTitleOfTheDetailPage() async throws {
        for (kennung, erwartet) in [(603 as Int?, "Matrix (deutsch)"), (nil, "The Matrix")] {
            let (container, sourceID) = try await katalog(kennung: kennung, titel: "Matrix (deutsch)")
            let artwork = RailArtworkStore(loader: TMDBHostedFake().makeLoader(
                container: container, store: TMDBTitleStore.make(modelContainer: container)
            ))
            let store = bed.makeStore(container, artwork: artwork)
            let platz = try #require(await store.slides(sourceID: sourceID, kind: .vod, hiddenGroupKeys: []).first)
            #expect(platz.title == erwartet)
            #expect(store.shown(platz).title == erwartet)

            artwork.noteDetailTitle("Besucht", showing: nil, for: CatalogEntryKey(
                sourceID: sourceID, kind: .vod, entryID: "matrix", catalogTitle: "The Matrix"
            ), generation: 0)
            #expect(store.shown(platz).title == "Besucht")
        }
    }

    /// B-972: Nach einem Neustart ist der Titel der besuchten Seite nicht mehr gemerkt. Die gespeicherten Anbieterangaben
    /// (Kennung oder Jahr) belegen dieselbe Zuordnung, beim Aufbau und für den aus der Datei geladenen Kopf.
    @Test(arguments: [(603 as Int?, nil as Int?), (nil, 1999)])
    func theVisitedTitleSurvivesARestart(kennung: Int?, jahr: Int?) async throws {
        let (container, sourceID) = try await katalog(kennung: nil, titel: "Matrix (deutsch)")
        let ordner = bed.makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: ordner) }
        let datei = CatalogHeroFileStore(directoryURL: ordner)
        let vorher = bed.makeStore(container, fileStore: datei)
        #expect(await vorher.slides(sourceID: sourceID, kind: .vod, hiddenGroupKeys: []).first?.title == "The Matrix")

        try await ProviderDetailCache.make(modelContainer: container).store(
            ItemMetadata(
                title: "The Matrix", posterURL: nil, plot: nil, year: jahr, rating: nil, genre: nil,
                durationSeconds: nil, tmdbID: kennung
            ),
            sourceID: sourceID, streamID: "matrix", fetchedAt: .distantPast
        )
        let geladen = bed.makeStore(container, fileStore: datei)
        #expect(await geladen.slides(sourceID: sourceID, kind: .vod, hiddenGroupKeys: []).first?.title == "Matrix (deutsch)")
        let neu = bed.makeStore(container)
        #expect(await neu.slides(sourceID: sourceID, kind: .vod, hiddenGroupKeys: []).first?.title == "Matrix (deutsch)")
    }

    @Test func aWeakMatchKeepsTheProviderPosterAndRatingButFillsTheTexts() async throws {
        let (container, sourceID) = try await katalog(kennung: nil)

        let erste = try #require(
            await bed.makeStore(container).slides(sourceID: sourceID, kind: .vod, hiddenGroupKeys: []).first
        )

        #expect(erste.posterURL == Self.anbieterCover, "Schwach: der Anbieter behält das Plakat.")
        #expect(erste.ratingText == "6.1", "Schwach: der Anbieter behält die Wertung.")
        // Der Kopf zeigt keinen Anbietertext und kein Anbieterjahr — TMDB füllt nur die Lücke.
        #expect(erste.overview == Self.tmdbText)
        #expect(erste.yearText == "1999")
    }

    @Test func aWeakMatchWithoutAProviderCoverFillsThePosterGap() async throws {
        let (container, sourceID) = try await katalog(kennung: nil, cover: nil, wertung: nil)

        let erste = try #require(
            await bed.makeStore(container).slides(sourceID: sourceID, kind: .vod, hiddenGroupKeys: []).first
        )

        #expect(erste.posterURL == Self.tmdbPoster)
        #expect(erste.ratingText == "7.4", "Eine TMDB-Wertung mit genug Stimmen füllt die Lücke.")
    }

    /// Injektionsfall (früher „der Kopf bleibt am geschlossenen Tor"): Die Policy des **Kopfes** ist nur
    /// noch das Tor der Trend-Felder. Die gespeicherte TMDB-Zeile erscheint auch bei geschlossener Policy;
    /// sie hängt an keinem Schalter, nur an der Güte der Zuordnung.
    @Test func aClosedTrendPolicyDoesNotHideTheTMDBRow() async throws {
        let (container, sourceID) = try await katalog(kennung: 603)
        let store = bed.makeStore(container, policy: EnrichmentPolicy(enrichmentEnabled: false))

        let erste = try #require(await store.slides(sourceID: sourceID, kind: .vod, hiddenGroupKeys: []).first)

        #expect(erste.overview == Self.tmdbText)
    }

    /// Ein TMDB-Schlüssel, der nach dem Start eintrifft, entwertet den gespeicherten Kopf (hart): Er wurde
    /// ohne TMDB gebaut und trägt Anbieterbilder.
    @Test func anArrivingTMDBKeyRebuildsTheStoredHeader() async throws {
        let container = try bed.makeContainer()
        let sourceID = UUID()
        try bed.insertSource(container, id: sourceID)
        try bed.insertMovie(
            container, streamID: "a", name: "Film A", sourceID: sourceID, logoURL: "https://anbieter.test/a.jpg"
        )
        let directory = bed.makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let fileStore = CatalogHeroFileStore(directoryURL: directory)

        _ = await bed.makeStore(container, fileStore: fileStore, hasTMDBKey: false)
            .slides(sourceID: sourceID, kind: .vod, hiddenGroupKeys: [])
        #expect(try #require(await fileStore.stored(sourceID: sourceID, kind: .vod)).key.hasTMDBKey == false)

        try bed.insertMovie(
            container, streamID: "b", name: "Film B", sourceID: sourceID,
            logoURL: "https://anbieter.test/b.jpg", firstSeenDaysAgo: 1
        )
        let slides = await bed.makeStore(container, fileStore: fileStore, hasTMDBKey: true)
            .slides(sourceID: sourceID, kind: .vod, hiddenGroupKeys: [])

        #expect(slides.map(\.title) == ["Film B", "Film A"], "neu gebaut, nicht aus der alten Datei")
        #expect(try #require(await fileStore.stored(sourceID: sourceID, kind: .vod)).key.hasTMDBKey)
    }
}

// MARK: - Ein Platz, ein Werk (B-972)

extension CatalogHeroStoreTMDBHostedTests {
    private struct Werk {
        let id: Int
        let jahr: Int
        let titel: String
    }

    private static let alt = Werk(id: 841, jahr: 1984, titel: "Dune – Der Wüstenplanet")
    private static let neu = Werk(id: 438_631, jahr: 2021, titel: "Dune (deutsch)")

    private func zeile(
        _ werk: Werk, _ art: TitleMediaType, in container: ModelContainer, vor: Double, name: String = "Dune",
        mitPlakat: Bool = true
    ) async throws {
        try await TMDBTitleStore.make(modelContainer: container).store(
            TMDBTitleDetails(
                tmdbID: werk.id, mediaType: art,
                posterURL: mitPlakat ? "https://image.tmdb.org/t/p/w500/\(werk.id).jpg" : nil,
                plotDeu: "Text \(werk.id)", plotEng: "Text \(werk.id)", genre: "Genre \(werk.id)", year: werk.jahr,
                rating: "7.\(werk.id % 10)", voteCount: 500, matchedTitle: werk.titel, hasFullDetails: true
            ),
            searchKey: try #require(TitleSearchKey.make(title: name, mediaType: art, year: werk.jahr)),
            alternateSearchKey: try #require(TitleSearchKey.make(title: name, mediaType: art, year: nil)),
            fetchedAt: Date(timeIntervalSinceNow: -vor)
        )
    }

    private func besuch(jahr: Int?, name: String = "Dune", in container: ModelContainer, _ sourceID: UUID) async throws {
        try await ProviderDetailCache.make(modelContainer: container).store(
            ItemMetadata(
                title: name, posterURL: nil, plot: nil, year: jahr, rating: nil, genre: nil, durationSeconds: nil, tmdbID: nil
            ),
            sourceID: sourceID, streamID: "dune"
        )
    }

    private func duneBett() async throws -> (ModelContainer, UUID) {
        let container = try bed.makeContainer()
        let sourceID = UUID()
        try bed.insertSource(container, id: sourceID)
        try bed.insertMovie(container, streamID: "dune", name: "Dune", sourceID: sourceID, logoURL: "https://anbieter.test/dune.jpg")
        // Das andere Werk ist die zuletzt gespeicherte Zeile unter dem bloßen Namen.
        try await zeile(Self.neu, .movie, in: container, vor: 100)
        try await zeile(Self.alt, .movie, in: container, vor: 1)
        return (container, sourceID)
    }

    private func pruefe(_ platz: CatalogHeroSlideModel?, zeigt werk: Werk) {
        #expect(platz?.title == werk.titel)
        // Das Plakat des Werks oder das des Anbieters zu diesem Eintrag, nie das eines anderen Werks.
        let erlaubt = ["https://image.tmdb.org/t/p/w500/\(werk.id).jpg", "https://anbieter.test/dune.jpg"]
        #expect(platz?.posterURL.map(erlaubt.contains) == true)
        #expect(platz?.overview == "Text \(werk.id)" && platz?.genreText == "Genre \(werk.id)")
        #expect(platz?.yearText == String(werk.jahr) && platz?.ratingText == "7.\(werk.id % 10)")
        #expect(platz?.workID == werk.id)
    }

    /// Zwei gleichnamige Werke: Das Anbieterjahr entscheidet, nicht die zuletzt gespeicherte Zeile — und der Platz trägt
    /// Titel, Plakat und Angaben desselben Werks, im Neubau und aus der Datei.
    @Test func twoWorksOfTheSameNameAreNeverMixed() async throws {
        let (container, sourceID) = try await duneBett()
        let ordner = bed.makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: ordner) }
        let datei = CatalogHeroFileStore(directoryURL: ordner)
        try await besuch(jahr: Self.alt.jahr, in: container, sourceID)
        pruefe(await bed.makeStore(container, fileStore: datei).slides(sourceID: sourceID, kind: .vod, hiddenGroupKeys: []).first, zeigt: Self.alt)

        // Die Detailseite löst später das andere Werk auf: Die Datei mischt nicht, der Kopf wird neu gebaut.
        try await besuch(jahr: Self.neu.jahr, in: container, sourceID)
        pruefe(await bed.makeStore(container, fileStore: datei).slides(sourceID: sourceID, kind: .vod, hiddenGroupKeys: []).first, zeigt: Self.neu)
        pruefe(await bed.makeStore(container).slides(sourceID: sourceID, kind: .vod, hiddenGroupKeys: []).first, zeigt: Self.neu)
    }

    /// Ein Trend-Platz, dessen Katalogeintrag ein anderes Werk ist, folgt ganz der Zuordnung der Detailseite.
    @Test func aTrendSlotFollowsTheWorkOfTheDetailPage() async throws {
        let (container, sourceID) = try await duneBett()
        try await besuch(jahr: Self.neu.jahr, in: container, sourceID)
        let store = bed.makeStore(container)
        let ziel = try #require(await store.slides(sourceID: sourceID, kind: .vod, hiddenGroupKeys: []).first).target
        func kandidat(_ id: Int) -> CatalogHeroCandidate {
            CatalogHeroCandidate(
                target: ziel, title: "Trend", groupTitle: "Filme", pot: .recentAndPopular,
                trendEntry: TrendingEntry(
                    id: id, title: "Trend", originalTitle: nil, posterPath: "/trend.jpg", backdropPath: nil, plot: "Trendtext",
                    year: 1984, rating: "9.9"
                ),
                newBadgeDate: nil
            )
        }
        let match = try #require(await store.cachedMatch(for: kandidat(Self.alt.id).target))
        #expect(match.details.tmdbID == Self.neu.id && match.quality == .trusted)
        #expect(store.belongsToOtherWork(match, than: kandidat(Self.alt.id).trendEntry))
        #expect(!store.belongsToOtherWork(match, than: kandidat(Self.neu.id).trendEntry))
        pruefe(store.model(for: CatalogHeroSlide(candidate: kandidat(Self.alt.id), posterURL: "/trend.jpg"), showing: match), zeigt: Self.neu)
    }

    /// Rückkehr von der Detailseite: Ein schon gebauter Platz wechselt ganz zum dort gezeigten Werk oder nur den Titel.
    @Test func aVisitMovesTheWholeSlotToTheOtherWork() async throws {
        let (container, sourceID) = try await duneBett()
        try await besuch(jahr: Self.alt.jahr, in: container, sourceID)
        let artwork = RailArtworkStore(loader: TMDBHostedFake().makeLoader(
            container: container, store: TMDBTitleStore.make(modelContainer: container)
        ))
        let store = bed.makeStore(container, artwork: artwork)
        let platz = try #require(await store.slides(sourceID: sourceID, kind: .vod, hiddenGroupKeys: []).first)
        pruefe(store.shown(platz), zeigt: Self.alt)

        try await besuch(jahr: Self.neu.jahr, in: container, sourceID)
        let match = try #require(await store.cachedMatch(for: platz.target))
        #expect(match.details.tmdbID == Self.neu.id && match.quality == .trusted)
        func besuche(_ titel: String, _ tmdb: MovieTMDBState?) {
            artwork.noteDetailTitle(titel, showing: tmdb, for: CatalogEntryKey(
                sourceID: sourceID, kind: .vod, entryID: "dune", catalogTitle: "Dune"
            ), generation: 0)
        }
        besuche(Self.neu.titel, MovieTMDBState(match: match, rich: nil))
        pruefe(store.shown(platz), zeigt: Self.neu)

        // Unsicher oder ohne Treffer zeigt die Seite den Namen des Eintrags; Angaben wechseln nicht.
        for tmdb in [MovieTMDBState(match: TMDBMatch(details: match.details, quality: .weak), rich: nil), nil] {
            besuche("Dune", tmdb)
            #expect(store.shown(platz) == platz.titled("Dune"))
        }
    }

    /// Die Seite des Anbieternamens trifft nur **unsicher** ein anderes Werk als die Karte: Nichts davon steht neben dem
    /// Plakat der Karte. Wird es später sicher, baut der Kopf neu, auch aus der Datei.
    @Test func aWeakDetailRowNeverFillsTheCardsSlot() async throws {
        let container = try bed.makeContainer()
        let sourceID = UUID()
        try bed.insertSource(container, id: sourceID)
        try bed.insertMovie(container, streamID: "dune", name: "Dune", sourceID: sourceID)
        try await zeile(Self.alt, .movie, in: container, vor: 1)
        try await zeile(Self.neu, .movie, in: container, vor: 1, name: "Le Dune")
        let ordner = bed.makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: ordner) }
        let datei = CatalogHeroFileStore(directoryURL: ordner)

        try await besuch(jahr: nil, name: "Le Dune", in: container, sourceID)
        let schwach = try #require(
            await bed.makeStore(container, fileStore: datei).slides(sourceID: sourceID, kind: .vod, hiddenGroupKeys: []).first
        )
        #expect(schwach.workID == Self.alt.id && schwach.title == "Dune")
        #expect(schwach.posterURL == "https://image.tmdb.org/t/p/w500/\(Self.alt.id).jpg")
        #expect(schwach.overview == "Text \(Self.alt.id)" && schwach.genreText == "Genre \(Self.alt.id)")

        try await besuch(jahr: Self.neu.jahr, name: "Le Dune", in: container, sourceID)
        pruefe(await bed.makeStore(container, fileStore: datei).slides(sourceID: sourceID, kind: .vod, hiddenGroupKeys: []).first, zeigt: Self.neu)
    }

    /// Die Karte hat Plakat und Wertung früher in der Sitzung gemerkt; seither liegt unter dem Namen ein anderes Werk.
    @Test func aRememberedCardPosterNeverStandsBesideANewerRow() async throws {
        let container = try bed.makeContainer()
        let sourceID = UUID()
        try bed.insertSource(container, id: sourceID)
        try bed.insertMovie(container, streamID: "dune", name: "Dune", sourceID: sourceID)
        try await zeile(Self.alt, .movie, in: container, vor: 100)
        let artwork = RailArtworkStore(loader: TMDBHostedFake().makeLoader(
            container: container, store: TMDBTitleStore.make(modelContainer: container)
        ))
        await artwork.hydrateFromCache(try #require(EnrichmentIdentity(title: "Dune", mediaType: .movie)))

        try await zeile(Self.neu, .movie, in: container, vor: 1)
        try await besuch(jahr: Self.neu.jahr, in: container, sourceID)
        pruefe(await bed.makeStore(container, artwork: artwork).slides(sourceID: sourceID, kind: .vod, hiddenGroupKeys: []).first, zeigt: Self.neu)
    }

    /// Ein gemerktes Plakat eines anderen Werks reserviert keinen Platz: Der nächste bebilderte Titel rückt nach. Nur wenn
    /// gar keiner ein Bild hat, steht genau ein Platz ohne da.
    @Test(arguments: [true, false])
    func aForeignCardPosterReservesNoSlot(mitNachruecker: Bool) async throws {
        let container = try bed.makeContainer()
        let sourceID = UUID()
        try bed.insertSource(container, id: sourceID)
        try bed.insertMovie(container, streamID: "dune", name: "Dune", sourceID: sourceID)
        if mitNachruecker {
            try bed.insertMovie(container, streamID: "b", name: "Film B", sourceID: sourceID, logoURL: "https://anbieter.test/b.jpg")
        }
        try await zeile(Self.alt, .movie, in: container, vor: 100)
        let artwork = RailArtworkStore(loader: TMDBHostedFake().makeLoader(
            container: container, store: TMDBTitleStore.make(modelContainer: container)
        ))
        await artwork.hydrateFromCache(try #require(EnrichmentIdentity(title: "Dune", mediaType: .movie)))
        try await zeile(Self.neu, .movie, in: container, vor: 1, mitPlakat: false)
        try await besuch(jahr: Self.neu.jahr, in: container, sourceID)

        let slides = await bed.makeStore(container, artwork: artwork).slides(sourceID: sourceID, kind: .vod, hiddenGroupKeys: [])
        #expect(slides.map(\.title) == [mitNachruecker ? "Film B" : Self.neu.titel])
        #expect(slides.map(\.posterURL) == [mitNachruecker ? "https://anbieter.test/b.jpg" : nil])
    }
}
