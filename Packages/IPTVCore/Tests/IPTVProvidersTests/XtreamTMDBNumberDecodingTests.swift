import Foundation
import Testing
@testable import IPTVProviders

/// B-908: Die `tmdb`-Felder lesen verunstaltete Rohwerte als Nummer; alle anderen
/// Zahlenfelder behalten ihr bisheriges Verhalten (`IntOrStringOptional`).
@Suite struct XtreamTMDBNumberDecodingTests {
    private func vod(tmdb: String) throws -> XtreamVODStream {
        let json = #"{"stream_id":1,"name":"Film","tmdb":\#(tmdb)}"#
        return try JSONDecoder().decode(XtreamVODStream.self, from: Data(json.utf8))
    }

    @Test(arguments: [
        (#""835767-""#, 835_767), (#""/793961""#, 793_961), (#""123""#, 123), ("456", 456),
        (#""123.0""#, 123), ("789.0", 789),
    ])
    func liestDieNummer(raw: String, expected: Int) throws {
        #expect(try vod(tmdb: raw).tmdbID == expected)
    }

    @Test(arguments: [
        #""0""#, "0", #""""#, "null", #""12/34""#, #""abc""#, "-5", #""99999999999999999999""#,
        // Negativer Text und Nachkomma-Zahl, als Zahl wie als Text.
        #""-5""#, "123.5", #""123.5""#, "-5.0",
    ])
    func ergibtKeineNummer(raw: String) throws {
        #expect(try vod(tmdb: raw).tmdbID == nil)
    }

    @Test func fehlenderSchluesselIstKeineNummer() throws {
        let stream = try JSONDecoder().decode(XtreamVODStream.self, from: Data(#"{"stream_id":1}"#.utf8))
        #expect(stream.tmdbID == nil)
    }

    @Test func serieUndSerienDetailLesenDieselbeRegel() throws {
        let series = try JSONDecoder().decode(
            XtreamSeries.self,
            from: Data(#"{"series_id":5,"name":"Serie","tmdb":"/793961"}"#.utf8)
        )
        #expect(series.tmdbID == 793_961)
        let detail = try JSONDecoder().decode(
            XtreamSeriesDetail.self,
            from: Data(#"{"name":"Serie","tmdb":"835767-"}"#.utf8)
        )
        #expect(detail.tmdbID == 835_767)
    }

    /// Die Gegenproben gelten an allen drei Dekodierstellen.
    @Test(arguments: [
        (#""835767-""#, Optional(835_767)), (#""/793961""#, 793_961), (#""-5""#, nil), (#""- 5""#, nil), (#""− 5""#, nil),
        ("123.5", nil), ("123.0", 123), ("true", nil), ("9007199254740993", 9_007_199_254_740_993),
    ])
    func alleDreiDekodierstellenLesenDieselbeRegel(raw: String, expected: Int?) throws {
        let vodValue = try vod(tmdb: raw).tmdbID
        let series = try JSONDecoder().decode(
            XtreamSeries.self, from: Data(#"{"series_id":5,"name":"Serie","tmdb":\#(raw)}"#.utf8)
        )
        let detail = try JSONDecoder().decode(
            XtreamSeriesDetail.self, from: Data(#"{"name":"Serie","tmdb":\#(raw)}"#.utf8)
        )
        #expect(vodValue == expected)
        #expect(series.tmdbID == expected)
        #expect(detail.tmdbID == expected)
    }

    @Test func andereZahlenfelderBleibenUnveraendert() throws {
        let stream = try JSONDecoder().decode(
            XtreamVODStream.self,
            from: Data(#"{"stream_id":1,"num":"835767-","is_adult":"1"}"#.utf8)
        )
        #expect(stream.num == nil)
        #expect(stream.isAdult == 1)
    }
}
