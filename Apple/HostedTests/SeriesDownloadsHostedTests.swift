import Foundation
import SwiftData
import Testing
import IPTVDesignSystem
import IPTVDownloads
import IPTVMetadata
import IPTVModels
import IPTVSync
@testable import IPTVPlayer_iOS

/// Downloads der Serienseiten (B-902 PR 5c, Plan 10 Punkt 6): Das **Serienplakat** neuer Downloads kommt
/// aus dem Stand der Detailseite (vertrauenswürdig TMDB, schwach das Anbieter-Cover); neue Downloads
/// tragen den sichtbaren Folgentitel unter dem Anbieter-Serientitel; fertige Downloads bleiben unverändert.
@MainActor
@Suite struct SeriesDownloadsHostedTests {
    private static let anbieterCover = "https://anbieter.example/cover.png"
    private static let tmdbPoster = "https://image.tmdb.org/t/p/w500/tmdb.jpg"
    typealias Visits = SeriesEnrichmentFlowHostedTests.SeriesVisits

    /// Das Plakat, das `SeriesDetailScreen.downloadSeriesPosterURL` an alle drei Wege (Einzelstart, Staffelstart,
    /// Bildnachtrag) gibt: die Plakat-Kandidaten des Detailstands, hier ohne tote Adressen.
    @MainActor
    private func downloadPoster(_ visits: Visits, title: String) async throws -> String? {
        let outcome = try await visits.open()
        return SeriesDetailDisplay.xtream(
            seriesTitle: title, logoURL: Self.anbieterCover, info: visits.info,
            tmdb: SeriesTMDBState.resolved(match: outcome.match, rich: outcome.rich), contentLanguage: .german
        ).posterURL(isUnavailable: { _ in false })
    }

    /// Ein Titel **ohne Jahr** mit gültiger Panel-Kennung ist auf der Detailseite vertrauenswürdig —
    /// der Download bekommt dasselbe TMDB-Plakat, nicht das Anbieter-Cover (die frühere zweite Auflösung im
    /// Kartenspeicher kannte die Kennung nicht und urteilte „schwach").
    @Test @MainActor func aTrustedMatchViaTheIDWithoutAYearGivesTheDownloadTheTMDBPoster() async throws {
        let visits = try Visits(
            fake: TMDBHostedFake(SeriesEnrichmentFlowHostedTests.tmdbSeries(name: "Serie TMDB")), source: source(),
            info: SeriesEnrichmentFlowHostedTests.panel(name: "Anbieter-Serie", tmdbID: 1_396, year: nil),
            catalogTitle: "Anbieter-Serie"
        )

        let poster = try await downloadPoster(visits, title: "Anbieter-Serie")

        #expect(poster == Self.tmdbPoster)
        #expect(
            DownloadArtworkPlan.posterURL(
                hasSeriesTitle: true, seriesPosterURL: poster, channelPosterURL: nil, channelLogoURL: Self.anbieterCover
            ) == Self.tmdbPoster
        )
    }

    /// Schwach (keine Kennung, kein Jahr): Das Anbieter-Cover bleibt das Bild des Downloads.
    @Test @MainActor func aWeakMatchKeepsTheProviderCoverForTheDownload() async throws {
        let visits = try Visits(
            fake: TMDBHostedFake(SeriesEnrichmentFlowHostedTests.tmdbSeries(id: 200, name: "WEAK SHOW")), source: source(),
            info: SeriesEnrichmentFlowHostedTests.panel(name: "Weak Show", tmdbID: nil, year: nil), catalogTitle: "Weak Show"
        )

        let poster = try await downloadPoster(visits, title: "Weak Show")

        #expect(poster == Self.anbieterCover)
    }

    /// Vor dem verbindlichen Detailergebnis gibt es keinen Bildkandidaten — ein vor der Auflösung
    /// gestarteter Download wird nur eingereiht, sein Bild trägt der Nachtrag nach. Danach ist der Kandidat das
    /// verbindliche Plakat (hier das vertrauenswürdige TMDB-Plakat, nicht das Anbieter-Cover).
    @Test @MainActor func aDownloadStartedBeforeTheBindingResultGetsTheBindingPosterAfterwards() async throws {
        let visits = try Visits(
            fake: TMDBHostedFake(SeriesEnrichmentFlowHostedTests.tmdbSeries(name: "Serie TMDB")), source: source(),
            info: SeriesEnrichmentFlowHostedTests.panel(name: "Anbieter-Serie", tmdbID: 1_396, year: nil),
            catalogTitle: "Anbieter-Serie"
        )
        let provisional = SeriesDetailDisplay.xtream(
            seriesTitle: "Anbieter-Serie", logoURL: Self.anbieterCover, info: visits.info, tmdb: nil, contentLanguage: .german
        )
        let outcome = try await visits.open()
        let binding = SeriesDetailDisplay.xtream(
            seriesTitle: "Anbieter-Serie", logoURL: Self.anbieterCover, info: visits.info,
            tmdb: SeriesTMDBState.resolved(match: outcome.match, rich: outcome.rich), contentLanguage: .german
        )

        let before = SeriesDownloadPoster.candidate(display: provisional, isBinding: false, isUnavailable: { _ in false })
        let afterwards = SeriesDownloadPoster.candidate(display: binding, isBinding: true, isUnavailable: { _ in false })

        #expect(before == nil, "Vorläufig: weder Anbieter-Cover noch Plakat eines vorläufigen Treffers wird gespeichert.")
        #expect(afterwards == Self.tmdbPoster)
        #expect(
            SeriesDownloadPoster.candidate(display: binding, isBinding: false, isUnavailable: { _ in false }) == nil,
            "Auch ein schon vorliegender Treffer zählt erst mit der Freigabe."
        )
    }

    /// Der Nachtragsschlüssel enthält den tatsächlichen Kandidaten: Ändert sich bei gleichem Werk und gleicher Güte nur
    /// das Plakat, läuft der Nachtrag erneut; die Freigabe selbst ändert ihn ebenfalls.
    @Test @MainActor func theBackfillKeyFollowsTheChosenCandidate() async throws {
        let visits = try Visits(
            fake: TMDBHostedFake(SeriesEnrichmentFlowHostedTests.tmdbSeries()), source: source(),
            info: SeriesEnrichmentFlowHostedTests.panel(name: "Anbieter-Serie", tmdbID: 1_396, year: nil),
            catalogTitle: "Anbieter-Serie"
        )
        let outcome = try await visits.open()
        let state = SeriesTMDBState.resolved(match: outcome.match, rich: outcome.rich)

        func key(binding: Bool, poster: String?) -> String {
            SeriesDownloadPoster.backfillPolicy(fingerprint: "fp", state: state, isBinding: binding, candidate: poster)
        }

        #expect(key(binding: true, poster: "https://a.example/1.jpg") == key(binding: true, poster: "https://a.example/1.jpg"))
        #expect(
            key(binding: true, poster: "https://a.example/1.jpg") != key(binding: true, poster: "https://a.example/2.jpg"),
            "Gleiches Werk, gleiche Güte, anderes Plakat: neuer Schlüssel."
        )
        #expect(key(binding: false, poster: nil) != key(binding: true, poster: "https://a.example/1.jpg"))
    }

    private func source() -> SourceSnapshot {
        SourceSnapshot(id: UUID(), kind: .xtream, displayName: "Test", credentialRef: UUID(), createdAt: Date())
    }

    /// Ein neuer Download trägt den **sichtbaren Folgentitel** (TMDB-Titel oder „Folge N“) unter dem Anbieter-
    /// Serientitel; der TMDB-Serientitel taucht nirgends auf, die Serienidentität bleibt der Anbieter-Titel.
    @Test func aNewDownloadTakesTheVisibleEpisodeTitleUnderTheProviderSeriesTitle() throws {
        let sourceID = UUID()
        for visible in ["Pilot", "Folge 2"] {
            let item = PlayableItem(
                streamID: "55", title: SeriesDownloadSupport.downloadTitle(seriesTitle: "Anbieter-Serie", episodeTitle: visible),
                kind: .series, sourceID: sourceID, seriesTitle: "Anbieter-Serie"
            )

            let seed = try #require(DownloadRequestSeed(item: item, providerArtworkURL: Self.anbieterCover))

            #expect(seed.displayTitle.contains(visible) && seed.displayTitle.contains("Anbieter-Serie"))
            #expect(!seed.displayTitle.contains("TMDB"))
            #expect(seed.episodeSeriesTitle == "Anbieter-Serie")
            #expect(seed.providerArtworkURL == Self.anbieterCover)
        }
    }

    /// Ein fertiger Download bleibt unverändert: Der Wiederhol-Weg liest Titel, Serientitel und Cover aus der Zeile,
    /// nicht aus der heutigen Anzeige.
    @Test func aFinishedDownloadKeepsItsStoredTitle() throws {
        let rowID = UUID()
        let download = OfflineDownload(
            streamID: "55", sourceID: UUID(), kind: .series, displayTitle: "Alte Serie — Alte Folge"
        )
        download.id = rowID
        let attempt = DownloadAttempt(downloadID: rowID, status: .failed, failureReason: .timedOut)
        attempt.download = download
        download.attempts = [attempt]
        download.currentAttemptID = attempt.attemptID
        let snapshot = DownloadSnapshot(download, currentAttempt: attempt, attempts: [attempt])

        let seed = try #require(DownloadRequestSeed(snapshot: snapshot))

        #expect(seed.displayTitle == "Alte Serie — Alte Folge")
    }
}
