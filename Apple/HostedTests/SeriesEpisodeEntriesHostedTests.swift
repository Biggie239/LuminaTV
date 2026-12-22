import Foundation
import Testing
import IPTVProviders
@testable import IPTVPlayer_iOS

/// B-1001: Die Folgenliste der Xtream-Serienseite wird bei jeder Auswertung gebaut, die Prüfung „gibt es diese Folge?“
/// läuft je Folgenzeile. Beides muss dasselbe liefern wie vorher, nur ohne die teure Wiederholung.
@MainActor
@Suite struct SeriesEpisodeEntriesHostedTests {
    private static func episode(_ id: Int?, number: Int?, season: Int?) -> XtreamEpisode {
        XtreamEpisode(id: id, episodeNum: number, title: "Folge", containerExtension: "mkv", season: season)
    }

    /// Zwei Staffeln, eine Folge ohne Kennung, eine ohne Nummer, eine mit abweichender Staffelangabe, wiederholte Nummern.
    private static let info = XtreamSeriesInfo(
        info: nil, seasons: nil,
        episodesBySeasonNumber: [
            2: [episode(201, number: 1, season: 2), episode(202, number: 2, season: nil), episode(nil, number: 3, season: 2)],
            1: [episode(101, number: 1, season: 1), episode(102, number: nil, season: 1), episode(103, number: 2, season: 5)]
        ]
    )

    @Test func entriesKeepOrderAndCarryTheSameLabelsAsPerEpisodeLocalization() throws {
        let entries = SeriesDetailScreen.episodeEntries(for: Self.info)
        #expect(entries.map(\.resolverEpisode.streamID) == ["101", "102", "103", "201", "202"])
        for entry in entries {
            let episode = entry.resolverEpisode
            let season = try #require(episode.seasonNumber)
            #expect(episode.id == episode.streamID)
            #expect(episode.seasonLabel == String(localized: "Staffel \(season.formatted())"))
            let expected = episode.episodeNumber.map { String(localized: "Folge \($0.formatted())") } ?? String(localized: "Folge")
            #expect(episode.episodeLabel == expected)
        }
        // Die abweichende Staffelangabe der Folge gilt, nicht der Schlüssel der Liste.
        #expect(entries.first { $0.resolverEpisode.streamID == "103" }?.resolverEpisode.seasonNumber == 5)
        #expect(entries.first { $0.resolverEpisode.streamID == "202" }?.resolverEpisode.seasonNumber == 2)
    }

    /// Dieselbe Menge wie die gebaute Liste, über das ganze Eingabe-Alphabet: vorhanden, fehlend, ohne Kennung,
    /// nicht kanonische Schreibweisen derselben Zahl, kein Text einer Zahl.
    @Test(arguments: ["101", "102", "103", "201", "202", "203", "999", "0101", "+101", " 101", "101 ", "", "abc", "-101"])
    func hasEpisodeMatchesTheBuiltList(_ episodeID: String) {
        let built = SeriesDetailScreen.episodeEntries(for: Self.info).contains { $0.resolverEpisode.id == episodeID }
        #expect(SeriesDetailScreen.hasEpisode(episodeID, in: .loaded(Self.info)) == built)
    }

    @Test func hasEpisodeIsFalseWithoutALoadedList() {
        #expect(!SeriesDetailScreen.hasEpisode("101", in: .loading))
        #expect(!SeriesDetailScreen.hasEpisode("101", in: .failed(message: "x", showsOfflineGuidance: false)))
    }
}
