import Testing
import Foundation
@testable import IPTVMetadata

/// B-628 — die Zuordnung Anbieter-Folge ↔ Folgentext. (Die frühere Datei `EpisodePlotCoreTests` trug
/// außerdem das Decoding der TMDB-Staffelantwort und den TMDB-Staffel-Cache; beides entfiel mit dem
/// TMDB-Abbau, B-822 PR 6. Die früheren TheTVDB-Gegenstücke (bis B-902 PR 8) und
/// `TitleEnrichmentStoreEpisodesTests`.)
@Suite struct EpisodePlotIndexTests {
    @Test func theIndexFindsTextsByEpisodeNumber() {
        let index = EpisodePlotIndex([
            SeasonEpisodePlot(seasonNumber: 1, episodeNumber: 1, plot: "Eins"),
            SeasonEpisodePlot(seasonNumber: 1, episodeNumber: 2, plot: "Zwei")
        ], season: 1)

        #expect(index.plot(forEpisode: 2, inSeason: 1) == "Zwei")
        #expect(index.plot(forEpisode: 3, inSeason: 1) == nil)
    }

    /// Der Kernfall der M3U-Bestände: Ohne erkennbare Folgennummer gibt es keinen Text — statt
    /// über die Position zu raten und womöglich die Handlung der falschen Folge zu verraten.
    @Test func anEpisodeWithoutANumberNeverGetsAText() {
        let index = EpisodePlotIndex([
            SeasonEpisodePlot(seasonNumber: 1, episodeNumber: 1, plot: "Eins")
        ], season: 1)

        #expect(index.plot(forEpisode: nil, inSeason: 1) == nil)
    }

    /// Texte einer anderen Staffel dürfen nicht durchschlagen.
    @Test func textsFromAnotherSeasonAreIgnored() {
        let index = EpisodePlotIndex([
            SeasonEpisodePlot(seasonNumber: 5, episodeNumber: 1, plot: "Falsche Staffel")
        ], season: 1)

        #expect(index.isEmpty)
        #expect(index.plot(forEpisode: 1, inSeason: 1) == nil)
    }

    /// Ein Index der VORHERIGEN Staffel darf beim Umschalten nicht durchschlagen.
    /// Sonst zeigte Folge 1 der neuen Staffel für die Dauer des Ladens den Text von Folge 1 der
    /// alten — genau der Schaden, den die Nummern-Zuordnung verhindern soll. Die Prüfung sitzt am
    /// LESEN, nicht an einer Aufräum-Reihenfolge: Sie kann nicht vergessen werden.
    @Test func anIndexOfAnotherSeasonNeverAnswers() {
        let index = EpisodePlotIndex([
            SeasonEpisodePlot(seasonNumber: 1, episodeNumber: 1, plot: "Staffel eins")
        ], season: 1)

        #expect(index.plot(forEpisode: 1, inSeason: 1) == "Staffel eins")
        #expect(index.plot(forEpisode: 1, inSeason: 2) == nil)
        #expect(index.plot(forEpisode: 1, inSeason: nil) == nil)
    }

    /// B-781: Titel werden über dieselbe Nummer zugeordnet wie Beschreibungen — und dieselbe
    /// Staffelprüfung gilt. Ein Titel an der falschen Folge behauptete schlicht eine andere Folge.
    @Test func theIndexFindsTitlesByEpisodeNumber() {
        let index = EpisodePlotIndex([
            SeasonEpisodePlot(seasonNumber: 1, episodeNumber: 1, title: "Der Anfang", plot: "Eins"),
            SeasonEpisodePlot(seasonNumber: 1, episodeNumber: 2, title: nil, plot: "Zwei")
        ], season: 1)

        #expect(index.title(forEpisode: 1, inSeason: 1) == "Der Anfang")
        #expect(index.title(forEpisode: 2, inSeason: 1) == nil, "ohne TMDB-Titel bleibt der Rückfall")
        #expect(index.title(forEpisode: 1, inSeason: 2) == nil, "andere Staffel")
        #expect(index.title(forEpisode: nil, inSeason: 1) == nil, "ohne Folgennummer keine Zuordnung")
    }

    /// Eine Staffel, die nur Titel trägt, ist nicht leer — sonst gälte sie als „nichts da".
    @Test func titlesAloneMakeTheIndexNonEmpty() {
        let index = EpisodePlotIndex([
            SeasonEpisodePlot(seasonNumber: 1, episodeNumber: 1, title: "Nur Titel", plot: nil)
        ], season: 1)

        #expect(!index.isEmpty)
        #expect(index.plot(forEpisode: 1, inSeason: 1) == nil)
    }

    @Test func emptyTextsCountAsMissing() {
        let index = EpisodePlotIndex([
            SeasonEpisodePlot(seasonNumber: 1, episodeNumber: 1, plot: ""),
            SeasonEpisodePlot(seasonNumber: 1, episodeNumber: 2, plot: "Da")
        ], season: 1)

        #expect(index.plot(forEpisode: 1, inSeason: 1) == nil)
        #expect(index.plot(forEpisode: 2, inSeason: 1) == "Da")
    }
}
