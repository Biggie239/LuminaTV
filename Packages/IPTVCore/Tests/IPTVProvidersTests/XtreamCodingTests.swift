import Testing
import Foundation
@testable import IPTVProviders

@Suite struct XtreamCodingTests {

    private struct Row: Codable {
        @IntOrStringOptional var num: Int?
        @StringOrNumberOptional var rating: String?
    }

    /// Fehlender Key (weder "num" noch "rating" im JSON) darf NICHT werfen, sondern nil liefern —
    /// echte Xtream-Panels lassen optionale Felder oft ganz weg.
    @Test func optionalWrappersTreatAbsentKeyAsNil() throws {
        let row = try JSONDecoder().decode(Row.self, from: Data("{}".utf8))
        #expect(row.num == nil)
        #expect(row.rating == nil)
    }

    /// Vorhandene Werte werden weiterhin tolerant geparst (Int-oder-String bzw. Zahl-oder-String).
    @Test func optionalWrappersStillParsePresentValues() throws {
        let row = try JSONDecoder().decode(Row.self, from: Data(#"{"num":"7","rating":6}"#.utf8))
        #expect(row.num == 7)
        #expect(row.rating == "6")
    }

    /// Manche Panels senden ganzzahlige IDs als Dezimal-String ("101.0") — darf nicht scheitern.
    @Test func intWrapperParsesDecimalString() throws {
        let row = try JSONDecoder().decode(Row.self, from: Data(#"{"num":"101.0"}"#.utf8))
        #expect(row.num == 101)
    }

    /// Manche Panels senden `category_id` als JSON-Zahl statt String — tolerant zu String normalisieren.
    @Test func categoryIDToleratesNumericJSON() throws {
        let cat = try JSONDecoder().decode(
            XtreamCategory.self,
            from: Data(#"{"category_id":1,"category_name":"News"}"#.utf8)
        )
        #expect(cat.categoryID == "1")
        #expect(cat.categoryName == "News")
    }

    /// Fehlt category_id, muss die Identifiable-id stabil sein (nicht pro Zugriff eine neue UUID).
    @Test func categoryIDFallbackIsStable() throws {
        let cat = try JSONDecoder().decode(XtreamCategory.self, from: Data(#"{"category_name":"News"}"#.utf8))
        #expect(cat.categoryID == nil)
        let first = cat.id
        let second = cat.id
        #expect(first == second)
        #expect(cat.id == "News")
    }

    /// `get_series_info` mit leerem Episoden-Array (`"episodes":[]`) darf nicht werfen — als „keine Episoden".
    @Test func seriesInfoTreatsEmptyEpisodesArrayAsNone() throws {
        let info = try JSONDecoder().decode(
            XtreamSeriesInfo.self,
            from: Data(#"{"info":{"name":"Show"},"episodes":[]}"#.utf8)
        )
        #expect(info.episodesBySeasonNumber.isEmpty)
        #expect(info.info?.name == "Show")
    }

    @Test func seriesEpisodeDecodesNestedProviderInfo() throws {
        let json = #"""
        {
          "id": "70001",
          "episode_num": 1,
          "title": "Ankunft",
          "container_extension": "mp4",
          "season": 1,
          "info": {
            "movie_image": "https://example.com/episode.jpg",
            "plot": "Die Familie erreicht ihr neues Zuhause.",
            "duration_secs": 3012,
            "duration": "00:50:12"
          }
        }
        """#

        let episode = try JSONDecoder().decode(XtreamEpisode.self, from: Data(json.utf8))

        #expect(episode.info == XtreamEpisodeInfo(
            image: "https://example.com/episode.jpg",
            plot: "Die Familie erreicht ihr neues Zuhause.",
            durationSeconds: 3012,
            duration: "00:50:12"
        ))
    }

    @Test func seriesEpisodeInfoToleratesStringDurationSeconds() throws {
        let episode = try JSONDecoder().decode(
            XtreamEpisode.self,
            from: Data(#"{"id":70002,"info":{"duration_secs":"2875"}}"#.utf8)
        )

        #expect(episode.info?.durationSeconds == 2875)
    }

    @Test func seriesEpisodeWithoutInfoRemainsDecodable() throws {
        let url = try #require(Bundle.module.url(forResource: "xtream_series_info", withExtension: "json"))
        let seriesInfo = try JSONDecoder().decode(XtreamSeriesInfo.self, from: Data(contentsOf: url))
        let episode = try #require(seriesInfo.episodesBySeasonNumber[1]?.first)

        #expect(episode.id == 70001)
        #expect(episode.info == nil)
    }

    @Test(arguments: ["[]", #""unexpected""#, "42"])
    func malformedSeriesEpisodeInfoIsIgnored(rawInfo: String) throws {
        let json = #"{"id":70003,"info":\#(rawInfo)}"#
        let episode = try JSONDecoder().decode(XtreamEpisode.self, from: Data(json.utf8))

        #expect(episode.id == 70003)
        #expect(episode.info == nil)
    }

    /// Überdimensionierte/NaN-Zahlen dürfen nicht crashen (`Int(Double)` würde trappen) — nil liefern.
    @Test func intWrapperDoesNotTrapOnOversizedNumber() throws {
        let row = try JSONDecoder().decode(Row.self, from: Data(#"{"num":1e19}"#.utf8))
        #expect(row.num == nil)
    }
}
