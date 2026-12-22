import Foundation
import Testing
@testable import IPTVProviders

/// B-889 — `backdrop_path` aus `get_vod_info` und `get_series_info`.
@Suite struct XtreamBackdropTests {
    private func vod(_ json: String) throws -> XtreamVODDetail {
        try JSONDecoder().decode(XtreamVODDetail.self, from: Data(json.utf8))
    }

    private func series(_ json: String) throws -> XtreamSeriesDetail {
        try JSONDecoder().decode(XtreamSeriesDetail.self, from: Data(json.utf8))
    }

    private let url1 = "https://image.tmdb.org/t/p/w1280/a.jpg"
    private let url2 = "http://203.0.113.5/b.jpg"

    @Test func decodesAllShapes() throws {
        #expect(try vod(#"{"name":"A","backdrop_path":["\#(url1)","\#(url2)"]}"#).backdropPath == [url1, url2])
        #expect(try vod(#"{"name":"A","backdrop_path":"\#(url1)"}"#).backdropPath == [url1])
        #expect(try vod(#"{"name":"A","backdrop_path":null}"#).backdropPath.isEmpty)
        #expect(try vod(#"{"name":"A"}"#).backdropPath.isEmpty)
        #expect(try vod(#"{"name":"A","backdrop_path":[]}"#).backdropPath.isEmpty)
        #expect(try vod(#"{"name":"A","backdrop_path":["",""]}"#).backdropURL == nil)
        #expect(try vod(#"{"name":"A","backdrop_path":["", " "]}"#).backdropURL == nil)
    }

    @Test func foreignElementsAreSkipped() throws {
        let detail = try vod(#"{"name":"A","backdrop_path":[null,7,{"x":1},["y"],"\#(url1)",true]}"#)
        #expect(detail.backdropPath == [url1])
        #expect(detail.backdropURL == url1)
    }

    @Test func foreignFieldTypesNeverThrow() throws {
        for value in [#"{"a":1}"#, "42", "true", "1.5"] {
            let detail = try vod(#"{"name":"A","plot":"P","rating":"7","backdrop_path":\#(value)}"#)
            #expect(detail.backdropPath.isEmpty)
            #expect(detail.name == "A")
            #expect(detail.plot == "P")
            #expect(detail.rating == "7")
        }
    }

    @Test func seriesInfoReadsBackdrop() throws {
        let info = try JSONDecoder().decode(
            XtreamSeriesInfo.self,
            from: Data(#"{"info":{"name":"S","backdrop_path":["\#(url1)"]},"episodes":{}}"#.utf8)
        )
        #expect(info.info?.backdropURL == url1)
        #expect(try series(#"{"name":"S","backdrop_path":"\#(url2)"}"#).backdropURL == url2)
        #expect(try series(#"{"name":"S","backdrop_path":{"a":1}}"#).backdropURL == nil)
        #expect(try series(#"{"name":"S"}"#).backdropURL == nil)
    }

    @Test func selectionRules() {
        #expect(XtreamBackdrop.firstUsableURL(in: []) == nil)
        #expect(XtreamBackdrop.firstUsableURL(in: ["ftp://h/x.jpg", "file:///x.jpg", "/t/p/x.jpg", "x.jpg", "https://", "http:///x"]) == nil)
        #expect(XtreamBackdrop.firstUsableURL(in: ["ftp://h/x.jpg", "  \(url1) "]) == url1)
        #expect(XtreamBackdrop.firstUsableURL(in: ["HTTPS://Host.example/x.jpg"]) == "HTTPS://Host.example/x.jpg")
        #expect(XtreamBackdrop.firstUsableURL(in: [url2, url1]) == url2)
    }

    @Test func seriesInfoRoundTrip() throws {
        let original = XtreamSeriesInfo(
            info: XtreamSeriesDetail(
                name: "S", cover: nil, plot: nil, cast: nil, genre: nil, categoryID: nil,
                backdropPath: [url1, url2]
            ),
            seasons: nil,
            episodesBySeasonNumber: [:]
        )
        let data = try JSONEncoder().encode(original)
        let decoded = try JSONDecoder().decode(XtreamSeriesInfo.self, from: data)
        #expect(decoded.info?.backdropPath == [url1, url2])
        #expect(decoded == original)
    }

    /// Alte Nutzlast aus `SeriesEpisodeListCache` ohne den Schlüssel bleibt lesbar.
    @Test func oldPayloadWithoutKeyStillDecodes() throws {
        let old = #"{"info":{"name":"S","cover":"c"},"episodes":{}}"#
        let decoded = try JSONDecoder().decode(XtreamSeriesInfo.self, from: Data(old.utf8))
        #expect(decoded.info?.name == "S")
        #expect(decoded.info?.backdropPath.isEmpty == true)
    }
}
