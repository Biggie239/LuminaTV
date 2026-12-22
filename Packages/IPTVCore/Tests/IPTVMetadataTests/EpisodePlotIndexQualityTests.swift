import Foundation
import Testing
@testable import IPTVMetadata

/// Folgentext nach Güte der Serienzuordnung (B-902 PR 5c, Plan 10 Punkt 5): Bei einer **schwachen** Zuordnung
/// steht ein vorhandener Anbietertext vor TMDB (Regel 5.2), TMDB füllt nur die Lücke. Der Folgentitel kennt
/// keinen Anbieter-Gegenspieler und bleibt TMDB beziehungsweise „Folge N" (siehe `title(forEpisode:inSeason:)`).
@Suite struct EpisodePlotIndexQualityTests {
    private func index(plot: String? = nil, fallbackPlot: String? = nil, title: String? = nil) -> EpisodePlotIndex {
        EpisodePlotIndex(
            [SeasonEpisodePlot(seasonNumber: 1, episodeNumber: 1, title: title, plot: plot, fallbackPlot: fallbackPlot)],
            season: 1
        )
    }

    private func text(
        _ index: EpisodePlotIndex, provider: String?, quality: TMDBMatchQuality, language: MetadataContentLanguage = .german
    ) -> String? {
        index.displayPlot(
            forEpisode: 1, inSeason: 1, providerText: provider, contentLanguage: language, quality: quality
        )
    }

    @Test func aWeakMatchPutsTheProviderTextBeforeTMDB() {
        let subject = index(plot: "TMDB deutsch", fallbackPlot: "TMDB english")

        #expect(text(subject, provider: "Anbietertext", quality: .weak) == "Anbietertext")
        #expect(text(subject, provider: "Anbietertext", quality: .trusted) == "TMDB deutsch")
    }

    @Test func aWeakMatchStillFillsTheGapWithTMDB() {
        let subject = index(plot: "TMDB deutsch", fallbackPlot: "TMDB english")

        #expect(text(subject, provider: nil, quality: .weak) == "TMDB deutsch")
        #expect(text(subject, provider: "  \n", quality: .weak) == "TMDB deutsch", "Leerraum zählt als fehlend.")
        #expect(text(index(plot: nil, fallbackPlot: "TMDB english"), provider: nil, quality: .weak) == "TMDB english")
    }

    @Test func theDefaultQualityKeepsTheTrustedRule() {
        let subject = index(plot: "TMDB deutsch")

        #expect(subject.displayPlot(forEpisode: 1, inSeason: 1, providerText: "Anbieter", contentLanguage: .german) == "TMDB deutsch")
    }

    @Test func theEpisodeTitleIgnoresTheQuality() {
        #expect(index(title: "TMDB-Titel").title(forEpisode: 1, inSeason: 1) == "TMDB-Titel")
        #expect(index().title(forEpisode: 1, inSeason: 1) == nil, "Dann zeigt die Seite „Folge N“, nie den Playlist-Namen.")
    }
}
