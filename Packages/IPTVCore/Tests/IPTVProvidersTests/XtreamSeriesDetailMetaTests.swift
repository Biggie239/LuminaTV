import Foundation
import Testing
@testable import IPTVProviders

/// B-840 — Wertung und Erscheinungsjahr aus dem `info`-Block von `get_series_info`.
@Suite struct XtreamSeriesDetailMetaTests {
    private func decode(_ json: String) throws -> XtreamSeriesDetail {
        try JSONDecoder().decode(XtreamSeriesDetail.self, from: Data(json.utf8))
    }

    /// Panels liefern die Wertung als Zahl oder Text — beide Formen kommen als Text an.
    @Test func ratingDecodesAsNumberOrText() throws {
        #expect(try decode(#"{"name":"A","rating":8}"#).rating == "8")
        #expect(try decode(#"{"name":"A","rating":"7.4"}"#).rating == "7.4")
        #expect(try decode(#"{"name":"A"}"#).rating == nil)
    }

    /// Beide Schreibweisen des Datums ergeben das Jahr; Unbrauchbares ergibt keines.
    @Test func releaseYearReadsBothKeySpellings() throws {
        #expect(try decode(#"{"name":"A","releaseDate":"2019-05-01"}"#).releaseYear == 2019)
        #expect(try decode(#"{"name":"A","release_date":"2021-11-12"}"#).releaseYear == 2021)
        #expect(try decode(#"{"name":"A","releaseDate":"","release_date":"2020"}"#).releaseYear == 2020)
        #expect(try decode(#"{"name":"A","releaseDate":"n/a"}"#).releaseYear == nil)
        #expect(try decode(#"{"name":"A"}"#).releaseYear == nil)
        #expect(try decode(#"{"name":"A","releaseDate":"9999-01-01"}"#).releaseYear == nil)
    }

    /// Ein Datum als Zahl oder in unerwarteter Form darf die Serien-Antwort nicht
    /// kippen — sonst fiele die ganze Folgenliste weg.
    @Test func unexpectedDateShapesNeverBreakDecoding() throws {
        #expect(try decode(#"{"name":"A","releaseDate":2017}"#).releaseYear == 2017)
        #expect(try decode(#"{"name":"A","release_date":{"y":2017}}"#).releaseYear == nil)
        #expect(try decode(#"{"name":"A","releaseDate":null}"#).releaseYear == nil)
        let info = try JSONDecoder().decode(
            XtreamSeriesInfo.self,
            from: Data(#"{"info":{"name":"A","releaseDate":[1,2]},"episodes":{}}"#.utf8)
        )
        #expect(info.info?.name == "A")
    }
}
