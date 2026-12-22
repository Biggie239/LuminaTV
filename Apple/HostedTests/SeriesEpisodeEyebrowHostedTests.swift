import Foundation
import Testing
import IPTVSync
@testable import IPTVPlayer_iOS

/// DES-0013 / B-881: Die Überzeile der Folgenzeile wiederholt den Rückfalltitel „Folge N" nicht,
/// sondern zeigt „S01 E01". Die Regel gilt gemeinsam für M3U und Xtream.
@Suite struct SeriesEpisodeEyebrowHostedTests {

    private func row(
        title: String, episodeLabel: String, season: Int?, number: Int?
    ) -> SeriesEpisodePresentation {
        SeriesEpisodePresentation(
            episode: SeriesEpisodeProgressResolver.Episode(
                streamID: "s", seasonLabel: "Staffel", seasonNumber: season,
                episodeLabel: episodeLabel, episodeNumber: number
            ),
            title: title, imageURL: nil, durationText: nil, plot: nil,
            isFinished: false, progressFraction: nil, remainingText: nil, isLatest: false
        )
    }

    @Test func fallbackTitleShowsSeasonAndEpisode() {
        #expect(row(title: "Folge 1", episodeLabel: "Folge 1", season: 1, number: 1).eyebrowText == "S01 E01")
    }

    @Test func realTitleKeepsTheEpisodeLabel() {
        #expect(
            row(title: "Fog Over the Pier", episodeLabel: "Folge 1", season: 1, number: 1).eyebrowText
                == "Folge 1"
        )
        #expect(
            row(title: "Fog Over the Pier", episodeLabel: "Episode 1", season: 1, number: 1).eyebrowText
                == "Episode 1"
        )
    }

    @Test func fallbackWithoutNumbersHasNoEyebrow() {
        #expect(row(title: "Folge 1", episodeLabel: "Folge 1", season: nil, number: 1).eyebrowText == nil)
        #expect(row(title: "Folge 1", episodeLabel: "Folge 1", season: 1, number: nil).eyebrowText == nil)
    }

    @Test func multiDigitNumbersAreNotTruncated() {
        #expect(
            row(title: "Folge 123", episodeLabel: "Folge 123", season: 12, number: 123).eyebrowText
                == "S12 E123"
        )
    }
}
