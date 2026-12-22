import Testing
import Foundation
import IPTVModels
import IPTVProviders
@testable import IPTVSync

/// B-822 PR 5a-2 — die Anbieter-Wertung auf dem Weg vom Xtream-Eintrag in die Katalogzeile;
/// Serien seit B-835.
@Suite struct ImportMappingProviderRatingTests {
    /// B-822 PR 5a-2 (E10): Die Anbieter-Wertung kommt kanonisch in die Zeile — Komma als Punkt,
    /// genau eine Nachkommastelle, größer 0 bis 10. Mehr Nachkommastellen werden kaufmännisch auf
    /// eine gerundet (Nutzerentscheid 2026-10-15, Gerätetest „7.335“). Alles andere: kein Abzeichen.
    @Test(arguments: [
        ("7.5", "7.5" as String?), ("7,5", "7.5"), ("8", "8.0"), (" 6.4 ", "6.4"), ("10", "10.0"),
        ("0.1", "0.1"), ("0", nil), ("0.0", nil), ("7.25", "7.3"), ("7,25", "7.3"), ("7.335", "7.3"),
        ("7.35", "7.4"), ("9.96", "10.0"), ("0.04", nil), ("10.04", nil), ("10.1", nil),
        ("11", nil), ("-1", nil), ("", nil), ("   ", nil), ("gut", nil), ("8/10", nil),
        ("1e1", nil), ("nan", nil), ("7.", nil), (".5", nil), ("1.2.3", nil)
    ])
    func xtreamVODNormalizesTheProviderRating(raw: String, expected: String?) {
        let stream = XtreamVODStream(
            num: 1, name: "The Great Adventure", streamID: 5001, streamIcon: nil, categoryID: nil,
            rating: raw, added: nil, containerExtension: nil
        )
        #expect(ImportMapping.xtreamVOD(stream).providerRating == expected)
    }

    @Test func xtreamVODWithoutRatingHasNone() {
        let stream = XtreamVODStream(
            num: 1, name: "The Great Adventure", streamID: 5001, streamIcon: nil, categoryID: nil,
            rating: nil, added: nil, containerExtension: nil
        )
        #expect(ImportMapping.xtreamVOD(stream).providerRating == nil)
    }

    /// B-835: Serien tragen die Wertung aus `get_series` nach derselben Regel wie Filme. Gemessen
    /// am 2026-10-28 liefert das Panel dort ganze Zahlen (`8`), eine Null heißt „unbewertet".
    @Test(arguments: [
        ("8", "8.0" as String?), ("7,5", "7.5"), ("0", nil), ("", nil), ("gut", nil)
    ])
    func xtreamSeriesNormalizesTheProviderRating(raw: String, expected: String?) {
        let series = XtreamSeries(
            num: 1, name: "Serie", seriesID: 7, cover: nil, categoryID: nil, plot: nil, rating: raw
        )
        #expect(ImportMapping.xtreamSeries(series).providerRating == expected)
    }

    @Test func xtreamSeriesWithoutRatingHasNone() {
        let series = XtreamSeries(
            num: 1, name: "Serie", seriesID: 7, cover: nil, categoryID: nil, plot: nil
        )
        #expect(ImportMapping.xtreamSeries(series).providerRating == nil)
    }

    /// B-835: Panels liefern `rating` in der Serien-Übersicht mal als Zahl, mal als Text — und
    /// manche gar nicht. Alle drei Formen müssen dekodieren.
    @Test func xtreamSeriesDecodesTheRatingAsNumberTextOrMissing() throws {
        let json = Data("""
        [{"series_id": 1, "name": "A", "rating": 8},
         {"series_id": 2, "name": "B", "rating": "7"},
         {"series_id": 3, "name": "C"}]
        """.utf8)
        let decoded = try JSONDecoder().decode([XtreamSeries].self, from: json)
        #expect(decoded.map(\.rating) == ["8", "7", nil])
        #expect(decoded.map { ImportMapping.xtreamSeries($0).providerRating } == ["8.0", "7.0", nil])
    }

    /// Eine Schnappschuss-Datei aus der Zeit vor der Spalte hat den Schlüssel nicht — sie muss
    /// weiter dekodieren, die Wertung ist dann `nil`.
    @Test func snapshotWithoutRatingKeyStillDecodes() throws {
        let old = CachedChannelSnapshot(streamID: "1", name: "Alt", kind: .vod, sourceID: nil)
        var json = try #require(
            JSONSerialization.jsonObject(with: JSONEncoder().encode(old)) as? [String: Any]
        )
        json.removeValue(forKey: "providerRating")
        let data = try JSONSerialization.data(withJSONObject: json)
        let decoded = try JSONDecoder().decode(CachedChannelSnapshot.self, from: data)
        #expect(decoded.providerRating == nil)
        #expect(decoded.name == "Alt")
    }

    @Test func snapshotCopyingARowCarriesTheProviderRating() {
        let row = CachedChannel(
            streamID: "1", name: "Film", kind: .vod, sourceID: UUID(), providerRating: "7.5"
        )
        #expect(CachedChannelSnapshot(copying: row).providerRating == "7.5")
    }
}
