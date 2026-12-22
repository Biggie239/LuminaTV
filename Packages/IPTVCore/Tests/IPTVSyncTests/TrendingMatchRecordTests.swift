import Foundation
import Testing
import IPTVModels
@testable import IPTVSync

/// `TrendingMatchRecord` (B-826): Die Datei trägt nur Kennungen. Die Zusage „keine Adresse, kein
/// Geheimnis" ist nur wahr, solange diese Tests sie festhalten.
@Suite("TrendingMatchRecord")
struct TrendingMatchRecordTests {
    private func channel(
        _ streamID: String, group: String? = "Filme", kind: ChannelKind = .vod
    ) -> CachedChannelSnapshot {
        CachedChannelSnapshot(copying: CachedChannel(
            streamID: streamID, name: "Geheimer Titel nutzer:passwort",
            logoURL: "https://host/logo/nutzer/geheim/1.png", groupTitle: group,
            streamURL: "https://host/movie/nutzer/geheim/\(streamID).mp4", kind: kind,
            plot: "Handlung geheim"
        ))
    }

    private func series(_ key: String, group: String?) -> CachedSeriesSnapshot {
        CachedSeriesSnapshot(
            sourceID: UUID(), groupTitle: group, seriesKey: key, displayTitle: "Geheime Serie",
            logoURL: "https://host/logo/nutzer/geheim/2.png", episodeCount: 3, plot: "Handlung geheim"
        )
    }

    private var sample: TrendingMatchRecord {
        TrendingMatchRecord(
            resolvedMovies: [
                (tmdbID: 7, resolution: .movie([channel("a"), channel("b")])),
                (tmdbID: 8, resolution: .miss)
            ],
            resolvedSeries: [
                (tmdbID: 1, resolution: .xtreamSeries([channel("s1", kind: .series)])),
                (tmdbID: 2, resolution: .m3uSeries([series("breaking bad", group: "DE"), series("breaking bad", group: nil)])),
                (tmdbID: 3, resolution: .miss)
            ]
        )
    }

    @Test func einTrefferlosesErgebnisFehltImDatensatz() {
        #expect(sample.movies.map(\.tmdbID) == [7])
        #expect(sample.series.map(\.tmdbID) == [1, 2])
    }

    @Test func filmUndXtreamSerieTragenNurStreamIDs() {
        #expect(sample.movies.first?.streamIDs == ["a", "b"])
        #expect(sample.series.first?.streamIDs == ["s1"])
        #expect(sample.series.first?.directory.isEmpty == true)
    }

    @Test func eineM3USerieTraegtImmerGruppeUndSchluessel() {
        let m3u = sample.series[1]
        #expect(m3u.streamIDs.isEmpty)
        #expect(m3u.directory == [
            .init(groupTitle: "DE", seriesKey: "breaking bad"),
            .init(groupTitle: nil, seriesKey: "breaking bad")
        ])
    }

    @Test func doppelteStreamIDsFallenWeg() {
        let record = TrendingMatchRecord(
            resolvedMovies: [(tmdbID: 1, resolution: .movie([channel("a"), channel("a", group: "Zweit")]))],
            resolvedSeries: []
        )
        #expect(record.movies.first?.streamIDs == ["a"])
    }

    @Test func einFilmInDerSerienlisteWirdIgnoriert() {
        let record = TrendingMatchRecord(
            resolvedMovies: [], resolvedSeries: [(tmdbID: 1, resolution: .movie([channel("a")]))]
        )
        #expect(record.series.isEmpty)
    }

    /// **Positivliste:** Der Datensatz trägt ausschließlich diese Felder. Ein neues Feld bricht den
    /// Test, bis jemand bewusst entscheidet, dass es geheimnisfrei ist.
    @Test func derDatensatzTraegtNurFelderDerPositivliste() {
        let erlaubt: Set<String> = [
            "movies", "series", "tmdbID", "streamIDs", "directory", "groupTitle", "seriesKey"
        ]
        var gesehen = Set<String>()
        func sammle(_ value: Any) {
            for child in Mirror(reflecting: value).children {
                // `some` ist das Etikett des Inhalts eines Optionals, kein Feld.
                if let label = child.label, label != "some" { gesehen.insert(label) }
                sammle(child.value)
            }
        }
        sammle(sample)

        #expect(gesehen.isSubset(of: erlaubt), "unerlaubt: \(gesehen.subtracting(erlaubt))")
        #expect(erlaubt.isSubset(of: gesehen), "Positivliste nicht ausgeschöpft: \(erlaubt.subtracting(gesehen))")
    }

    /// Die JSON-Bytes selbst: keine Adresse, kein Titel, keine Beschreibung — auch nicht der
    /// Pfad-Teil einer Xtream-Adresse oder ein `%2F`.
    @Test func dieJSONBytesEnthaltenWederAdressenNochProvidertexte() throws {
        let data = try JSONEncoder().encode(sample)
        let text = try #require(String(bytes: data, encoding: .utf8))

        for verboten in ["geheim", "passwort", "nutzer", "http", "host", "%2F", "Handlung", "Titel"] {
            #expect(!text.contains(verboten), "'\(verboten)' darf nicht in der Datei stehen")
        }
    }

    @Test func rundwegBewahrtDenDatensatz() throws {
        let data = try JSONEncoder().encode(sample)

        #expect(try JSONDecoder().decode(TrendingMatchRecord.self, from: data) == sample)
    }

    @Test func einLeererDatensatzIstGueltigUndHatRundweg() throws {
        let leer = TrendingMatchRecord(movies: [], series: [])
        let data = try JSONEncoder().encode(leer)

        #expect(try JSONDecoder().decode(TrendingMatchRecord.self, from: data) == leer)
    }
}
