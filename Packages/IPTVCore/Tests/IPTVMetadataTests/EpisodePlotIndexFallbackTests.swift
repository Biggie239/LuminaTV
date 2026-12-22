import Foundation
import Testing
import IPTVModels
@testable import IPTVMetadata

/// Der englische Rückfall im Folgen-Index (B-822, E4): Titel füllt die Lücke direkt, die
/// Beschreibung bleibt getrennt, damit der Anbietertext davor stehen kann.
@Suite struct EpisodePlotIndexFallbackTests {
    private func index(_ episodes: [SeasonEpisodePlot]) -> EpisodePlotIndex {
        EpisodePlotIndex(episodes, season: 1)
    }

    @Test func aMissingTitleIsFilledByTheFallbackTitle() {
        let result = index([SeasonEpisodePlot(seasonNumber: 1, episodeNumber: 1, plot: nil, fallbackTitle: "The Start")])

        #expect(result.title(forEpisode: 1, inSeason: 1) == "The Start")
    }

    @Test func aGermanTitleWinsOverTheFallbackTitle() {
        let result = index([
            SeasonEpisodePlot(seasonNumber: 1, episodeNumber: 1, title: "Der Einstieg", plot: nil, fallbackTitle: "The Start")
        ])

        #expect(result.title(forEpisode: 1, inSeason: 1) == "Der Einstieg")
    }

    @Test func theFallbackPlotStaysSeparateFromThePlot() {
        let result = index([SeasonEpisodePlot(seasonNumber: 1, episodeNumber: 1, plot: nil, fallbackPlot: "English one.")])

        #expect(result.plot(forEpisode: 1, inSeason: 1) == nil, "Der englische Text ist kein deutscher.")
        #expect(result.fallbackPlot(forEpisode: 1, inSeason: 1) == "English one.")
        #expect(result.isEmpty == false)
    }

    @Test func theFallbackIsAnswerToItsOwnSeasonOnly() {
        let result = index([SeasonEpisodePlot(seasonNumber: 1, episodeNumber: 1, plot: nil, fallbackPlot: "English one.")])

        #expect(result.fallbackPlot(forEpisode: 1, inSeason: 2) == nil, "Ein Text an der falschen Folge ist schlimmer als keiner.")
        #expect(result.fallbackPlot(forEpisode: nil, inSeason: 1) == nil)
    }

    // swiftlint:disable large_tuple
    // Deutsch → Anbieter → Englisch: Der Anbietertext steht vor dem englischen Rückfall.
    @Test(arguments: [
        (MetadataContentLanguage.german, "Deutsch.", "English.", "Anbieter.", "Deutsch."),
        (.german, nil, "English.", "Anbieter.", "Anbieter."),
        (.german, nil, "English.", nil, "English."),
        (.german, nil, nil, "Anbieter.", "Anbieter."),
        (.english, "English.", nil, "Anbieter.", "English."),
        (.english, nil, nil, "Anbieter.", "Anbieter.")
    ] as [(MetadataContentLanguage, String?, String?, String?, String)])
    // swiftlint:enable large_tuple
    func theDisplayedPlotFollowsThePlotSelection(
        _ language: MetadataContentLanguage, _ plot: String?, _ fallback: String?, _ provider: String?, _ expected: String
    ) {
        let result = index([
            SeasonEpisodePlot(seasonNumber: 1, episodeNumber: 1, plot: plot, fallbackPlot: fallback)
        ])

        #expect(result.displayPlot(forEpisode: 1, inSeason: 1, providerText: provider, contentLanguage: language) == expected)
    }

    @Test func noTextAnywhereMeansNoDisplayedPlot() {
        #expect(index([]).displayPlot(forEpisode: 1, inSeason: 1, providerText: nil, contentLanguage: .german) == nil)
    }

    @Test func aPayloadWithoutFallbackFieldsStillDecodes() throws {
        let legacy = Data(#"[{"episodeNumber":1,"title":"Eins","plot":"Text"}]"#.utf8)

        let entries = try JSONDecoder().decode([SeasonEpisodePlotPayload].self, from: legacy)

        #expect(entries.first?.fallbackPlot == nil && entries.first?.fallbackTitle == nil)
        #expect(entries.first?.plot == "Text")
    }
}
