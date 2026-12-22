import Foundation
import Testing
import SwiftData
import IPTVMetadata
import IPTVModels
import IPTVProviders
import IPTVSync
@testable import IPTVPlayer_iOS

/// Die echten Screen-Ladeabläufe mit Transportzähler: Wiederöffnung ohne Netzabruf,
/// Erneuerung nach Quellenaktualisierung, Fehler bleiben beim nächsten Besuch wiederholbar.
///
/// **Film = TMDB (B-902 PR 5a):** kein Schalter, der Schlüssel entscheidet. Die **Serien** (TMDB seit PR 5c)
/// stehen in `SeriesEnrichmentFlowHostedTests`.
/// Zähltests (Plan 10.8): 1 / 2 / 3 Anfragen gelten für eine **erfolgreiche** kalte Auflösung; „0 warm" setzt
/// gültige Werk- und Zusatzdaten voraus.
@Suite struct DetailEnrichmentFlowHostedTests {
    /// Die Panel-Basis: Jahr 1999, damit die Zuordnung über den Namen vertrauenswürdig ist.
    static let matrixPanel = ItemMetadata(
        title: "The Matrix", posterURL: nil, plot: nil, year: 1999, rating: nil, genre: nil,
        durationSeconds: nil, tmdbID: nil
    )

    struct CountingPanel: MetadataProvider {
        let counter: Counter
        var base = DetailEnrichmentFlowHostedTests.matrixPanel
        func metadata(for streamID: String, source: SourceSnapshot) async throws -> ItemMetadata {
            counter.increment()
            return base
        }
    }

    final class Counter: @unchecked Sendable {
        private let lock = NSLock()
        private var value = 0
        var count: Int { lock.withLock { value } }
        func increment() { lock.withLock { value += 1 } }
    }

    private func source() -> SourceSnapshot {
        SourceSnapshot(id: UUID(), kind: .xtream, displayName: "Test", credentialRef: UUID(), createdAt: Date())
    }

    // MARK: - Film

    /// Der Ablauf des Bildschirms: kalt öffnen, vollständigen Stand in die Sitzung legen, erneut öffnen.
    @MainActor
    struct MovieVisits {
        let fake: TMDBHostedFake
        let container: ModelContainer
        let store: TMDBTitleStore
        let panel = Counter()
        let session = DetailMetadataStore(catalogGeneration: DetailCatalogGeneration())
        let source: SourceSnapshot
        let base: ItemMetadata
        /// Der rohe Katalogname, unter dem die Kachel den Film sucht.
        let catalogTitle: String
        /// Die Kennung des Anbieters aus der Katalogzeile (Listenkennung), falls die Kachel eine kennt.
        let catalogTMDBID: Int?

        init(
            fake: TMDBHostedFake, source: SourceSnapshot, base: ItemMetadata = DetailEnrichmentFlowHostedTests.matrixPanel,
            catalogTitle: String = "The Matrix", catalogTMDBID: Int? = nil
        ) throws {
            self.fake = fake
            self.source = source
            self.base = base
            self.catalogTitle = catalogTitle
            self.catalogTMDBID = catalogTMDBID
            container = try ModelContainerFactory.makeInMemoryContainer()
            store = TMDBTitleStore.make(modelContainer: container)
        }

        /// Schlüssel der Sitzung — mit Inhaltssprache (Plan 10.4).
        func movieKey(language: MetadataContentLanguage = .german) -> DetailSessionKey {
            DetailSessionKey(
                sourceID: source.id, itemID: "1",
                policyFingerprint: DetailSessionIdentity.tmdbPolicyFingerprint(
                    keyGeneration: 0, contentLanguage: language,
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
        ) -> MovieEnrichmentFlow {
            MovieEnrichmentFlow(
                base: CountingPanel(counter: panel, base: base), store: store,
                makeAccess: { [fake] in hasKey ? fake.access : nil }, rejectionMemo: memo,
                catalogTitle: catalogTitle, streamID: "1", source: source, contentLanguage: language,
                catalogTMDBID: catalogTMDBID
            )
        }

        /// So öffnet die Seite: gehaltener Stand aus der Sitzung, danach Ablauf und Ablage (nur vollständig).
        @discardableResult
        func open(
            hasKey: Bool = true, language: MetadataContentLanguage = .german, useSession: Bool = true,
            memo: CardArtworkLoader? = nil
        ) async throws -> MovieEnrichmentFlow.Outcome {
            let key = movieKey(language: language)
            let held = useSession ? session.movieState(for: key) : nil
            let outcome = try await flow(hasKey: hasKey, language: language, memo: memo)
                .run(held: held, onBase: { _, _ in })
            if outcome.isComplete, let tmdb = MovieTMDBState.resolved(match: outcome.match, rich: outcome.rich) {
                session.store(.init(metadata: outcome.metadata, tmdb: tmdb), for: key, generation: 0)
            }
            return outcome
        }
    }

    /// Kalt ohne Kennung: eine Suche plus ein Detailabruf; zweites Öffnen aus der Sitzung ohne Panel und Netz.
    @Test @MainActor func aSessionHitNeedsNeitherThePanelNorARequest() async throws {
        let fake = TMDBHostedFake(.init(169, "The Matrix", year: 1999))
        let visits = try MovieVisits(fake: fake, source: source())

        let first = try await visits.open()
        let requestsAfterFirst = fake.requestCount
        let second = try await visits.open()

        #expect(requestsAfterFirst == 2, "Kalt ohne Kennung: Suche plus genau ein Detailabruf.")
        #expect(fake.detailPaths.count == 1)
        #expect(fake.requestCount == requestsAfterFirst, "Zweites Öffnen braucht keine Anfrage.")
        #expect(visits.panel.count == 1, "Die Basis kommt beim zweiten Öffnen aus der Sitzung.")
        #expect(first.isComplete && second.isComplete)
        #expect(first.match != nil && first.rich != nil && second.rich == first.rich)
        #expect(second.metadata == first.metadata)
    }

    /// Nach einer Quellenaktualisierung kostet ein warmer Titel genau einen Detailabruf mehr — in einer
    /// frischen Sitzung (die Sitzung würde ohnehin per Katalogzahl verworfen).
    @Test @MainActor func aSourceRefreshFetchesTheRichDetailExactlyOnceMore() async throws {
        let fake = TMDBHostedFake(.init(169, "The Matrix", year: 1999))
        let visits = try MovieVisits(fake: fake, source: source())
        try await visits.open()
        let searchesBefore = fake.searchQueries.count
        try visits.refreshSource()

        let renewed = try await visits.open(useSession: false)
        let afterRenewal = fake.requestCount
        try await visits.open(useSession: false)

        #expect(renewed.rich != nil && renewed.isComplete)
        #expect(fake.detailPaths.count == 2, "Genau ein weiterer Detailabruf.")
        #expect(fake.searchQueries.count == searchesBefore, "Keine neue Suche: die Zeile ist warm.")
        #expect(fake.requestCount == afterRenewal, "Danach wieder 0.")
    }

    /// Zuordnung und reiche Angaben machen **eine** Titelsuche; die Basis bleibt unverschmolzen.
    @Test @MainActor func aMovieVisitNeedsOneSearchForMatchAndRichDetail() async throws {
        let fake = TMDBHostedFake(.init(169, "The Matrix", year: 1999))
        let visits = try MovieVisits(fake: fake, source: source())

        let outcome = try await visits.open()

        #expect(fake.searchQueries.count == 1, "Eine Titelsuche für Zuordnung und reiche Angaben zusammen.")
        #expect(outcome.match?.details.tmdbID == 169 && outcome.match?.quality == .trusted)
        #expect(outcome.metadata == DetailEnrichmentFlowHostedTests.matrixPanel, "Die Basis wird nicht verschmolzen.")
        #expect(outcome.rich?.director == "Dora Regie")
    }

    /// Ein fehlgeschlagener Detailabruf bleibt nicht als fertig in der Sitzung hängen; der nächste Besuch holt ihn nach.
    @Test @MainActor func aFailedRichFetchIsRetriedOnTheNextOpening() async throws {
        let fake = TMDBHostedFake(.init(169, "The Matrix", year: 1999))
        let visits = try MovieVisits(fake: fake, source: source())
        try await visits.open()

        try visits.refreshSource()
        fake.fail(withStatus: 500)
        let failed = try await visits.open(useSession: false)
        fake.fail(withStatus: nil)
        let recovered = try await visits.open(useSession: false)

        #expect(failed.rich == nil && !failed.isComplete, "Ohne gültige reiche Angaben ist der Stand nicht fertig.")
        #expect(recovered.rich != nil && recovered.isComplete, "Der nächste Besuch holt die reichen Angaben nach.")
    }

    /// Scheitert die Zuordnung beim ersten Besuch nur vorübergehend, bleibt die Sitzung nicht für immer
    /// ohne sie: Nichts wird abgelegt, der zweite Besuch wiederholt die Anreicherung, der dritte kommt aus der Sitzung.
    /// (Das Panel läuft dabei erneut — im Betrieb liegt davor der lokale Anbieter-Cache.)
    @Test @MainActor func aFailedMatchIsRetriedOnTheNextOpening() async throws {
        let fake = TMDBHostedFake(.init(169, "The Matrix", year: 1999))
        let visits = try MovieVisits(fake: fake, source: source())

        fake.fail(withStatus: 500)
        let first = try await visits.open()
        let storedAfterFailure = visits.session.movieState(for: visits.movieKey())
        fake.fail(withStatus: nil)
        let second = try await visits.open()
        let requestsAfterSecond = fake.requestCount
        let third = try await visits.open()

        #expect(first.match == nil && first.rich == nil && !first.isComplete)
        #expect(storedAfterFailure == nil, "Ein Stand ohne Zuordnung wird nicht als fertig abgelegt.")
        #expect(second.match != nil && second.rich != nil && second.isComplete)
        #expect(fake.requestCount == requestsAfterSecond, "Dritter Besuch: aus der Sitzung, 0 Anfragen.")
        #expect(third.match == second.match && third.rich == second.rich)
        #expect(visits.panel.count == 2, "Das Panel lief bei den zwei Besuchen ohne gehaltenen Stand.")
    }

    // MARK: - Bekannte Zeile sofort (Gerätetest 2026-10-15)

    /// Die Zeile des Films wird gelesen unter dem rohen Katalognamen, ohne Panel und Zugang.
    @Test @MainActor func aKnownMovieMatchComesFromTheLocalStoreWithoutAPanelOrARequest() async throws {
        let fake = TMDBHostedFake(.init(169, "The Matrix", year: 1999))
        let visits = try MovieVisits(fake: fake, source: source())
        let beforeAnyVisit = await visits.flow().knownMatch(providerTMDBID: nil)
        let opened = try await visits.open()
        let requestsAfterVisit = fake.requestCount
        let panelCalls = visits.panel.count

        let known = await visits.flow(hasKey: false).knownMatch(providerTMDBID: nil)

        #expect(beforeAnyVisit == nil)
        #expect(known != nil && known?.details.tmdbID == opened.match?.details.tmdbID)
        #expect(fake.requestCount == requestsAfterVisit)
        #expect(visits.panel.count == panelCalls)
    }
}

// MARK: - Ohne Schlüssel (kein Schalter mehr)

extension DetailEnrichmentFlowHostedTests {

    /// Ohne Schlüssel bleibt die Anbieterbasis, und alles Gespeicherte ist trotzdem sichtbar — kein
    /// Transportaufruf, kein Fehlerbild.
    @Test @MainActor func withoutAKeyTheProviderBaseStaysAndStoredDataIsStillVisible() async throws {
        let fake = TMDBHostedFake(.init(169, "The Matrix", year: 1999))
        let visits = try MovieVisits(fake: fake, source: source())
        let enriched = try await visits.open()
        let requestsBefore = fake.requestCount
        let panelBefore = visits.panel.count

        let keyless = try await visits.open(hasKey: false, useSession: false)

        #expect(enriched.match != nil && enriched.rich != nil, "Der Speicher ist gefüllt.")
        #expect(keyless.metadata == DetailEnrichmentFlowHostedTests.matrixPanel, "Die Anbieterbasis bleibt unverschmolzen.")
        #expect(keyless.match?.details.tmdbID == 169, "Die gespeicherte Zeile bleibt sichtbar.")
        #expect(keyless.rich == enriched.rich, "Auch die gespeicherten reichen Angaben.")
        #expect(fake.requestCount == requestsBefore, "Transportzähler: kein Request.")
        #expect(visits.panel.count == panelBefore + 1, "Die Anbieterbasis wird weiter geladen.")
    }

    /// Ohne Schlüssel und ohne Bestand: nur die Anbieterbasis, nichts Halbes, kein Netz.
    @Test @MainActor func withoutAKeyAndWithoutStoredDataOnlyTheProviderBaseRemains() async throws {
        let fake = TMDBHostedFake(.init(169, "The Matrix", year: 1999))
        let visits = try MovieVisits(fake: fake, source: source())

        let outcome = try await visits.open(hasKey: false)

        #expect(outcome.metadata == DetailEnrichmentFlowHostedTests.matrixPanel)
        #expect(outcome.match == nil && outcome.rich == nil && !outcome.isComplete)
        #expect(visits.session.movieState(for: visits.movieKey()) == nil, "Unvollständig wird nicht abgelegt.")
        #expect(fake.requestCount == 0)
    }

    /// M3U-Film: dieselbe Zusage mit der Playlist-Basis — ohne Schlüssel kein Netz, Gespeichertes bleibt sichtbar.
    @Test @MainActor func aPlaylistMovieWithoutAKeyStillShowsStoredData() async throws {
        let fake = TMDBHostedFake(.init(169, "The Matrix", year: 1999))
        let visits = try MovieVisits(fake: fake, source: source())
        func flow(hasKey: Bool) -> MovieEnrichmentFlow {
            MovieEnrichmentFlow(
                base: PlaylistMovieMetadataProvider(title: "The Matrix (1999)", plot: "Playlist-Text"),
                store: visits.store, makeAccess: { [fake] in hasKey ? fake.access : nil }, rejectionMemo: nil,
                catalogTitle: "The Matrix (1999)", streamID: "1", source: visits.source, contentLanguage: .german
            )
        }
        let on = try await flow(hasKey: true).run(held: nil, onBase: { _, _ in })
        let requestsBefore = fake.requestCount

        let off = try await flow(hasKey: false).run(held: nil, onBase: { _, _ in })

        #expect(on.match?.details.tmdbID == 169, "Gegenprobe: mit Schlüssel gibt es die Zuordnung.")
        #expect(off.match?.details.tmdbID == 169 && off.rich != nil, "Ohne Schlüssel bleibt Gespeichertes sichtbar.")
        #expect(off.metadata.plot == "Playlist-Text" && off.metadata.tmdbID == nil)
        #expect(fake.requestCount == requestsBefore)
    }

    /// Sitzungsschlüssel: Schlüssel-Generation, Schlüssel-Abdruck und Inhaltssprache trennen die Stände.
    @Test @MainActor func aSessionStateDoesNotCrossAKeyOrLanguageChange() async throws {
        let fake = TMDBHostedFake(.init(169, "The Matrix", year: 1999))
        let visits = try MovieVisits(fake: fake, source: source())
        let german = visits.movieKey(language: .german)
        let english = visits.movieKey(language: .english)
        let otherKey = DetailSessionKey(
            sourceID: visits.source.id, itemID: "1",
            policyFingerprint: DetailSessionIdentity.tmdbPolicyFingerprint(
                keyGeneration: 0, contentLanguage: .german,
                resolveKey: { ResolvedTMDBKey(apiKey: "anderer", fingerprint: "anderer-fp") }
            )
        )
        let newGeneration = DetailSessionKey(
            sourceID: visits.source.id, itemID: "1",
            policyFingerprint: DetailSessionIdentity.tmdbPolicyFingerprint(
                keyGeneration: 1, contentLanguage: .german,
                resolveKey: { ResolvedTMDBKey(apiKey: "hosted-test-key", fingerprint: "hosted-fp") }
            )
        )

        try await visits.open()

        #expect(visits.session.movieState(for: german) != nil)
        #expect(visits.session.movieState(for: english) == nil, "Deutscher Stand erscheint nie unter Englisch.")
        #expect(visits.session.movieState(for: otherKey) == nil, "Ein neuer Schlüssel zeigt keinen Stand der Zeit davor.")
        #expect(visits.session.movieState(for: newGeneration) == nil, "Eine neue Generation lädt neu.")
    }

    /// Die TMDB-Fassung des Abdrucks: ohne Schlüssel ein fester Wert, mit Schlüssel dessen Abdruck, nie der Schlüssel.
    @Test func theTMDBSessionIdentityFollowsTheKeyAndTheLanguage() {
        let none = DetailSessionIdentity.tmdbCredentialFingerprint(resolveKey: { nil })
        let some = DetailSessionIdentity.tmdbCredentialFingerprint(
            resolveKey: { ResolvedTMDBKey(apiKey: "geheim", fingerprint: "abc123") }
        )

        #expect(none == "kein-schluessel")
        #expect(some == "abc123" && !some.contains("geheim"))
        #expect(
            DetailSessionIdentity.tmdbEnrichmentFingerprint(keyGeneration: 3, contentLanguage: .german)
                != DetailSessionIdentity.tmdbEnrichmentFingerprint(keyGeneration: 3, contentLanguage: .english)
        )
    }
}
