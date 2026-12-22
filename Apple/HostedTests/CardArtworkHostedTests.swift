import Foundation
import SwiftData
import Testing
import IPTVDesignSystem
import IPTVMetadata
import IPTVModels
import IPTVProviders
import IPTVSync
@testable import IPTVPlayer_iOS

/// B-902 PR 4a: Was eine Kachel **sichtbar** zeigt — an der Ausgabe von `RailArtworkStore` mit bewusst
/// widersprüchlichen Daten (Anbieter sagt A, TMDB sagt B). Geprüft wird nicht die Regel allein
/// (`TMDBCardRulesTests` im Paket), sondern ihre Verdrahtung: Ablage nach Güte, Leser, Anzeige-Abbildung.
@MainActor
@Suite struct CardArtworkHostedTests {
    private static let quelle = UUID()
    private static let anbieterCover = "https://anbieter.example/cover.png"
    private static let tmdbPoster = "https://image.tmdb.org/t/p/w500/tmdb.jpg"

    private struct Aufbau {
        let speicher: RailArtworkStore
        let netz: TMDBHostedFake
        let container: ModelContainer
    }

    /// Alle Tests mit `policy` an, außer dort, wo das alte Tor das Thema ist.
    private func aufbau(
        _ netz: TMDBHostedFake, policy: (() -> EnrichmentPolicy)? = { EnrichmentPolicy(enrichmentEnabled: true) }
    ) throws -> Aufbau {
        let behaelter = try ModelContainerFactory.makeInMemoryContainer()
        let loader = netz.makeLoader(container: behaelter)
        let speicher = policy.map { RailArtworkStore(loader: loader, policy: $0) } ?? RailArtworkStore(loader: loader)
        return Aufbau(speicher: speicher, netz: netz, container: behaelter)
    }

    private func film(
        _ name: String = "The Matrix", id: Int? = nil, cover: String? = anbieterCover, rating: String? = nil,
        kind: ChannelKind = .vod
    ) -> CachedChannel {
        CachedChannel(
            streamID: "\(name)-\(id ?? 0)", name: name, logoURL: cover, kind: kind, sourceID: Self.quelle,
            providerTMDBID: id, providerRating: rating
        )
    }

    // MARK: - Plakat

    @Test func aTrustedTMDBPosterBeatsALivingProviderCover() async throws {
        let bed = try aufbau(TMDBHostedFake(.init(603, "The Matrix", file: "tmdb.jpg")))
        let karte = film(id: 603)

        await bed.speicher.loadIfNeeded(for: karte)

        #expect(bed.speicher.effectiveProviderPosterURL(for: karte) == Self.anbieterCover, "Das Cover lebt.")
        #expect(bed.speicher.posterURL(for: karte) == Self.tmdbPoster, "Vertrauenswürdig: TMDB gewinnt.")
        #expect(bed.netz.paths == ["/3/movie/603"], "Genau ein Abruf — Plakat und Wertung aus einer Zeile.")
    }

    @Test func aWeakMatchKeepsTheProviderCoverAndFillsOnlyAGap() async throws {
        let bed = try aufbau(TMDBHostedFake(.init(603, "The Matrix", file: "tmdb.jpg")))
        let mitCover = film(cover: Self.anbieterCover)
        let ohneCover = film(cover: nil)

        await bed.speicher.loadIfNeeded(for: mitCover)

        #expect(bed.speicher.posterURL(for: mitCover) == nil, "Schwach (kein Jahr, keine Kennung): der Anbieter gewinnt.")
        #expect(bed.speicher.posterURL(for: ohneCover) == Self.tmdbPoster, "Ohne Anbieter-Cover füllt TMDB die Lücke.")
        let angezeigt = CatalogItemMapping.catalogItem(
            for: mitCover, sourceName: "Quelle", posterURL: bed.speicher.posterURL(for: mitCover)
        )
        #expect(angezeigt.posterURLString == Self.anbieterCover)
    }

    /// Das Jahr im Namen belegt die Zuordnung: gleiches Jahr gewinnt, ein weit abweichendes bleibt schwach.
    @Test func theYearInTheNameDecidesTrustWithoutAProviderID() async throws {
        let bed = try aufbau(TMDBHostedFake(.init(603, "The Matrix", file: "tmdb.jpg", year: 1999)))
        let passend = film("The Matrix (1999)")
        let abweichend = film("The Matrix (2010)")

        await bed.speicher.loadIfNeeded(for: passend)
        await bed.speicher.loadIfNeeded(for: abweichend)

        #expect(bed.speicher.posterURL(for: passend) == Self.tmdbPoster)
        #expect(bed.speicher.posterURL(for: abweichend) == nil, "Einzeltreffer, aber Jahr weit daneben: schwach.")
    }

    @Test func aDeadTMDBImageFallsBackToTheProviderCover() async throws {
        let bed = try aufbau(TMDBHostedFake(.init(603, "The Matrix", file: "tmdb.jpg")))
        let karte = film(id: 603)
        await bed.speicher.loadIfNeeded(for: karte)
        #expect(bed.speicher.posterURL(for: karte) == Self.tmdbPoster)

        bed.speicher.markPosterUnavailable(Self.tmdbPoster, kind: .definitive)

        #expect(bed.speicher.posterURL(for: karte) == nil, "Das tote TMDB-Bild wird nicht mehr gemeldet.")
        let angezeigt = CatalogItemMapping.catalogItem(
            for: karte, sourceName: "Quelle", posterURL: bed.speicher.posterURL(for: karte)
        )
        #expect(angezeigt.posterURLString == Self.anbieterCover, "Die Kachel zeigt wieder den Anbieter.")
    }

    /// PR 4a: Die gezielte Zustellung (`applyResolvedPoster`) fragt je Karte mit
    /// deren Anbieter-Cover. Ein Plakat aus schwacher Zuordnung verdrängt ein lebendes Cover nicht,
    /// füllt aber eine coverlose Karte (Plan 5.2).
    @Test func aWeakPosterByKeyRespectsTheProviderCoverOfTheReceivingCard() async throws {
        let bed = try aufbau(TMDBHostedFake(.init(603, "The Matrix", file: "tmdb.jpg")))
        let karte = film(cover: Self.anbieterCover)
        let identitaet = try #require(bed.speicher.posterIdentity(for: karte))

        _ = await bed.speicher.resolvedPosterKey(identitaet)

        #expect(bed.speicher.posterURL(for: karte) == nil, "Die Kachel-Anzeige behält das Anbieter-Cover.")
        #expect(bed.speicher.posterURL(forKey: identitaet.displayKey, providerPoster: Self.anbieterCover) == nil)
        #expect(bed.speicher.posterURL(forKey: identitaet.displayKey, providerPoster: nil) != nil,
                "Eine coverlose Karte bekommt das schwache TMDB-Plakat als Lückenfüller.")
    }

    @Test func aTrustedTMDBPosterShowsInTheMappedItemInsteadOfTheProviderCover() async throws {
        let bed = try aufbau(TMDBHostedFake(.init(603, "The Matrix", file: "tmdb.jpg")))
        let karte = film(id: 603)
        await bed.speicher.loadIfNeeded(for: karte)

        let angezeigt = CatalogItemMapping.catalogItem(
            for: karte, sourceName: "Quelle", posterURL: bed.speicher.posterURL(for: karte)
        )

        #expect(angezeigt.posterURLString == Self.tmdbPoster)
    }

    @Test func aSeriesIsLoadedByTitleAndShownByQuality() async throws {
        let bed = try aufbau(TMDBHostedFake(.init(9, "Dark", file: "dark.jpg", type: .tv, year: 2017)))

        await bed.speicher.loadIfNeeded(seriesTitle: "Dark (2017)", providerPosterURL: Self.anbieterCover)

        #expect(bed.netz.paths == ["/3/search/tv"], "Auch mit Anbieter-Cover lädt die Serie ihren Treffer.")
        #expect(
            bed.speicher.posterURL(seriesTitle: "Dark (2017)", providerPosterURL: Self.anbieterCover)?
                .contains("dark.jpg") == true,
            "Jahr im Titel passt: vertrauenswürdig."
        )
        #expect(bed.speicher.posterURL(seriesTitle: "Dark", providerPosterURL: Self.anbieterCover) == nil)
    }

    // MARK: - Wertung

    private func bewertung(
        votes: Int, rating: Double = 7.4, providerRating: String?, id: Int? = 603
    ) async throws -> String? {
        let bed = try aufbau(TMDBHostedFake(.init(603, "The Matrix", file: "tmdb.jpg", rating: rating, votes: votes)))
        let karte = film(id: id, rating: providerRating)
        await bed.speicher.loadIfNeeded(for: karte)
        return bed.speicher.ratingText(for: karte)
    }

    @Test func aTrustedTMDBRatingWithEnoughVotesBeatsTheProviderRating() async throws {
        #expect(try await bewertung(votes: 500, providerRating: "6.1") == "7.4")
        #expect(try await bewertung(votes: 20, providerRating: "6.1") == "7.4", "Genau die Mindestzahl gilt.")
    }

    @Test func tooFewVotesLeaveTheProviderRating() async throws {
        #expect(try await bewertung(votes: 19, providerRating: "6.1") == "6.1")
        #expect(try await bewertung(votes: 19, providerRating: nil) == nil, "Ohne Anbieter-Wertung keine.")
    }

    @Test func aTMDBRatingOfZeroLeavesTheProviderRating() async throws {
        #expect(try await bewertung(votes: 900, rating: 0, providerRating: "6.1") == "6.1")
        #expect(try await bewertung(votes: 900, rating: 0, providerRating: nil) == nil)
    }

    @Test func aWeakMatchKeepsTheProviderRatingButFillsAGap() async throws {
        #expect(try await bewertung(votes: 500, providerRating: "6.1", id: nil) == "6.1")
        #expect(try await bewertung(votes: 500, providerRating: nil, id: nil) == "7.4", "Lückenfüller.")
        #expect(try await bewertung(votes: 10, providerRating: nil, id: nil) == nil)
    }

    /// Ein Treffer **ohne** TMDB-Plakat, aber mit Wertung meldet seinen Schlüssel — sonst
    /// zöge die gezielte Zustellung der Startseite die Zahl einer kalt gebauten Karte nie nach.
    @Test func aRatingOnlyHitIsReportedAsANewCardValue() async throws {
        let bed = try aufbau(TMDBHostedFake(.init(603, "The Matrix", hasPoster: false, rating: 8.2, votes: 900)))
        let karte = film(id: 603, rating: "6.1")
        let identitaet = try #require(bed.speicher.posterIdentity(for: karte))
        #expect(bed.speicher.ratingText(for: karte) == "6.1", "Kalt: die Anbieter-Wertung.")

        let gemeldet = await bed.speicher.resolvedPosterKey(identitaet)

        #expect(gemeldet == identitaet.displayKey)
        #expect(bed.speicher.posterURL(for: karte) == nil, "Kein TMDB-Plakat.")
        #expect(bed.speicher.ratingText(for: karte) == "8.2")
        #expect(bed.speicher.hasCardValue(for: karte), "Die Fokuszeile liest daran neu.")
        #expect(await bed.speicher.resolvedPosterKey(identitaet) == nil, "Ein zweites Mal ist nichts neu.")
    }

    /// Eine Zeile ohne Plakat und ohne gültige Wertung (nur ein Jahr) ist trotzdem
    /// ein Kartenwert — die tvOS-Fokuszeile liest daran ihr Jahr nach.
    @Test func aRowWithOnlyAYearStillCountsAsACardValue() async throws {
        let bed = try aufbau(TMDBHostedFake(.init(603, "The Matrix", hasPoster: false, votes: 0)))
        let karte = film(id: 603, rating: "6.1")
        let identitaet = try #require(bed.speicher.posterIdentity(for: karte))
        #expect(!bed.speicher.hasCardValue(for: karte))

        #expect(await bed.speicher.resolvedPosterKey(identitaet) == identitaet.displayKey)

        #expect(bed.speicher.hasCardValue(for: karte))
        #expect(bed.speicher.posterURL(for: karte) == nil)
        #expect(bed.speicher.ratingText(for: karte) == "6.1", "Ohne Stimmen bleibt die Anbieter-Wertung.")
    }

    /// Eine M3U-Serie (ohne Anbieter-Wertung, schwach zugeordnet) zeigt die
    /// TMDB-Wertung als Lückenfüller — ab der Mindeststimmenzahl.
    @Test func anM3USeriesShowsTheTMDBRatingAsAGapFiller() async throws {
        let bed = try aufbau(TMDBHostedFake(.init(9, "Dark", file: "dark.jpg", type: .tv, rating: 8.7, votes: 3_000)))
        #expect(bed.speicher.ratingText(seriesTitle: "Dark") == nil, "Kalt: keine.")

        await bed.speicher.loadIfNeeded(seriesTitle: "Dark")

        #expect(bed.speicher.ratingText(seriesTitle: "Dark") == "8.7")

        let wenige = try aufbau(TMDBHostedFake(.init(9, "Dark", file: "dark.jpg", type: .tv, rating: 8.7, votes: 3)))
        await wenige.speicher.loadIfNeeded(seriesTitle: "Dark")
        #expect(wenige.speicher.ratingText(seriesTitle: "Dark") == nil, "Zu wenige Stimmen.")
    }

    @Test func aLiveChannelHasNoRatingAndNoLookup() async throws {
        let bed = try aufbau(TMDBHostedFake(.init(603, "The Matrix", file: "tmdb.jpg")))
        let sender = film("The Matrix", id: 603, rating: "9.0", kind: .live)

        await bed.speicher.loadIfNeeded(for: sender)

        #expect(bed.speicher.ratingText(for: sender) == nil)
        #expect(bed.speicher.posterURL(for: sender) == nil)
        #expect(bed.netz.requestCount == 0)
    }

    @Test func aSeriesRatingFollowsTheSameRule() async throws {
        let bed = try aufbau(TMDBHostedFake(.init(9, "Dark", file: "dark.jpg", type: .tv, rating: 8.7, votes: 3_000)))
        let serie = CachedChannel(
            streamID: "s", name: "Dark", logoURL: Self.anbieterCover, kind: .series, sourceID: Self.quelle,
            providerTMDBID: 9, providerRating: "7.0"
        )

        await bed.speicher.loadIfNeeded(for: serie)

        #expect(bed.speicher.ratingText(for: serie) == "8.7")
    }

    // MARK: - Szenenbilder und Bühne (Injektionsfall und Vorgabe)

    /// **Injektionsfall** (B-902 PR 4b; früher „Update-Schutz am alten Tor"): Seit PR 4b ist die Vorgabe
    /// des Speichers offen (`EnrichmentPolicy.standard`, siehe `backdropsLoadByTheStoresFactoryPolicy`) —
    /// Szenenbilder und Bühne lesen TMDB. Eine **eingespeiste** geschlossene Policy hält den Speicher
    /// weiterhin zu: Er holt und zeigt dann kein Szenenbild und fragt dafür nicht einmal nach. Die Ausgabe der Bühne steht in `HeroStageFieldsHostedTests`.
    /// **Jeder Netzversuch für ein Bühnenbild folgt erst auf `budget.take()`.** Leerer Vorrat: kein Abruf; ein
    /// Vorrat: genau ein Versuch; ein gespeicherter Treffer braucht keinen Vorrat und keinen Abruf.
    @Test func aStageBackdropReachesTheNetworkOnlyAfterTheBudgetAllowsIt() async throws {
        let bed = try aufbau(TMDBHostedFake(.init(603, "The Matrix", file: "tmdb.jpg")))
        let karte = film(id: 603)
        let identitaet = try #require(bed.speicher.backdropIdentity(for: karte))

        #expect(await bed.speicher.loadBackdropWithinBudget(identitaet, budget: HeroLookupBudget(limit: 0)) == false)
        #expect(await bed.speicher.loadBackdropWithinBudget(identitaet, budget: nil) == false)
        #expect(bed.netz.requestCount == 0, "Leerer Vorrat: kein Netzadapter-Aufruf.")

        let vorrat = HeroLookupBudget(limit: 1)
        #expect(await bed.speicher.loadBackdropWithinBudget(identitaet, budget: vorrat))
        #expect(bed.netz.requestCount == 1, "Ein Vorrat: genau ein Versuch.")

        // Gespeichert: ein frischer Speicher über demselben Lader liest den Bestand, ohne Vorrat und ohne Abruf.
        let frisch = RailArtworkStore(loader: bed.speicher.loader, policy: { EnrichmentPolicy(enrichmentEnabled: true) })
        #expect(await frisch.loadBackdropWithinBudget(identitaet, budget: HeroLookupBudget(limit: 0)))
        #expect(bed.netz.requestCount == 1, "Bestandstreffer: kein weiterer Abruf.")
    }

    @Test func anInjectedClosedPolicyKeepsBackdropsBehindTheGate() async throws {
        let zu: () -> EnrichmentPolicy = { EnrichmentPolicy(enrichmentEnabled: false) }
        let bed = try aufbau(TMDBHostedFake(.init(603, "The Matrix", file: "tmdb.jpg")), policy: zu)
        let karte = film(id: 603)

        await bed.speicher.loadBackdropIfNeeded(for: karte)

        #expect(bed.speicher.backdropURL(for: karte) == nil)
        #expect(bed.speicher.backdropIdentity(for: karte) == nil)
        #expect(bed.netz.requestCount == 0, "Kein Abruf für das Szenenbild.")
    }

    /// **B-902 PR 4b:** Ohne eingespeiste Policy gilt `EnrichmentPolicy.standard` — das Szenenbild lädt,
    /// ohne Schalter, und die Bühnen-Identität ist offen.
    @Test func backdropsLoadByTheStoresFactoryPolicy() async throws {
        let bed = try aufbau(TMDBHostedFake(.init(603, "The Matrix", file: "tmdb.jpg")), policy: nil)
        let karte = film(id: 603)

        await bed.speicher.loadBackdropIfNeeded(for: karte)

        #expect(bed.speicher.policy() == .standard)
        #expect(bed.speicher.backdropIdentity(for: karte) != nil)
        #expect(bed.speicher.backdropURL(for: karte) == "https://image.tmdb.org/t/p/w1280/tmdb.jpg")
    }

    @Test func backdropsLoadOnceTheGateIsOpen() async throws {
        let bed = try aufbau(TMDBHostedFake(.init(603, "The Matrix", file: "tmdb.jpg")))
        let karte = film(id: 603)

        await bed.speicher.loadBackdropIfNeeded(for: karte)

        #expect(bed.speicher.backdropURL(for: karte) == "https://image.tmdb.org/t/p/w1280/tmdb.jpg")
        #expect(bed.netz.paths == ["/3/movie/603"], "Der Kurzabruf trägt das Szenenbild — kein Vollabruf.")
    }

    // MARK: - Update-Test mit Altbestand

    /// **Update von 1.4 mit gefülltem Altbestand:** Zeilen der TheTVDB-Tabelle (und der TMDB-1.1-Tabelle)
    /// im Store dürfen an keiner Kachel erscheinen — weder als Plakat, Szenenbild oder Wertung noch über
    /// die Lese-Wege der Bühne und des Kopfes (`cachedDetails`). Die Kachel zeigt allein den Anbieter.
    @Test func rowsOfTheTheTVDBTableNeverAppearOnATile() async throws {
        let bed = try aufbau(TMDBHostedFake())
        let karte = film(id: 603, rating: "6.1")
        let schluessel = try #require(EnrichmentIdentity(channel: karte)).searchKey
        let kontext = ModelContext(bed.container)
        kontext.insert(CachedTitleEnrichment(
            tvdbID: 603, mediaTypeRawValue: "movie", providerTMDBID: 603, searchKey: schluessel,
            posterURL: "https://artworks.thetvdb.com/banners/alt.jpg",
            backdropURL: "https://artworks.thetvdb.com/banners/alt-bd.jpg", year: 1999, hasFullDetails: true
        ))
        kontext.insert(CachedEnrichment(
            tmdbID: 603, mediaTypeRawValue: "movie", posterURL: "https://image.tmdb.org/t/p/w500/alt11.jpg",
            backdropURL: "https://image.tmdb.org/t/p/w1280/alt11-bd.jpg", rating: "9.9", year: 1999,
            searchKey: schluessel, matchedTitle: "The Matrix"
        ))
        try kontext.save()
        let identitaet = try #require(EnrichmentIdentity(channel: karte))

        await bed.speicher.loadIfNeeded(for: karte)
        await bed.speicher.loadBackdropIfNeeded(for: karte)
        await bed.speicher.hydrateFromCache(identitaet)

        #expect(bed.speicher.posterURL(for: karte) == nil)
        #expect(bed.speicher.backdropURL(for: karte) == nil)
        #expect(bed.speicher.ratingText(for: karte) == "6.1", "Nur die Anbieter-Wertung.")
        #expect(await bed.speicher.cachedDetails(for: identitaet) == nil)
        #expect(await bed.speicher.identitiesWithBackdrop([identitaet]).isEmpty)
        let angezeigt = CatalogItemMapping.catalogItem(for: karte, sourceName: "Quelle", posterURL: nil)
        #expect(angezeigt.posterURLString == Self.anbieterCover)
    }

    /// Dasselbe ohne Anbieter-Cover: Die Kachel bleibt leer, statt eine Altzeile zu zeigen.
    @Test func oldRowsNeverFillAGapEither() async throws {
        let bed = try aufbau(TMDBHostedFake())
        let karte = film(cover: nil)
        let kontext = ModelContext(bed.container)
        kontext.insert(CachedTitleEnrichment(
            tvdbID: 1, mediaTypeRawValue: "movie", searchKey: try #require(EnrichmentIdentity(channel: karte)).searchKey,
            posterURL: "https://artworks.thetvdb.com/banners/alt.jpg", hasFullDetails: true
        ))
        try kontext.save()

        await bed.speicher.loadIfNeeded(for: karte)

        #expect(bed.speicher.posterURL(for: karte) == nil)
    }
}
