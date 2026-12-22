import Foundation
import Testing
import IPTVModels
import IPTVSync
@testable import IPTVMetadata

/// Zugangsdaten in Bildadressen dürfen nie in die Kopf-Datei (ADR 0002).
@Suite("CatalogHeroPersistence")
struct CatalogHeroPersistenceTests {
    private static let secret = "GEHEIM-4711"

    // MARK: - Alphabet der Regel

    @Test(arguments: [
        ("https://bilder.example/p.jpg", true),
        ("http://bilder.example:8080/a/p.jpg", true),
        ("HTTPS://bilder.example/p.jpg", true),
        ("", true),
        ("https://\(secret):x@bilder.example/p.jpg", false),
        ("https://nutzer:\(secret)@bilder.example/p.jpg", false),
        ("https://nutzer@bilder.example/p.jpg", false),
        ("https://bilder.example/p.jpg?token=\(secret)", false),
        ("https://bilder.example/p.jpg?", false),
        ("https://bilder.example/p.jpg#\(secret)", false),
        ("https://bilder.example/p.jpg#", false),
        ("ftp://bilder.example/p.jpg", false),
        ("file:///p.jpg", false),
        ("bilder.example/p.jpg", false),
        ("ht tp://kaputt", false),
        (" https://bilder.example/p.jpg", false),
    ])
    func regelJeBestandteil(address: String, clean: Bool) {
        #expect(CatalogHeroPersistence.isCleanAddress(address) == clean)
    }

    @Test func nilIstInOrdnung() {
        #expect(CatalogHeroPersistence.isCleanAddress(nil))
    }

    // MARK: - Jede Zielart, jedes Feld

    private func movieSlide(logo: String? = nil, stream: String? = nil, poster: String? = nil, second: Bool = false)
        -> CatalogHeroSlideModel {
        let first = CachedChannelSnapshot(streamID: "a", name: "A", logoURL: "https://b.test/a.jpg", kind: .vod, sourceID: nil)
        let other = CachedChannelSnapshot(
            streamID: "b", name: "B", logoURL: logo, streamURL: stream, kind: .vod, sourceID: nil
        )
        return CatalogHeroSlideModel(
            id: "m", target: .movie(CatalogHeroVersions(second ? [first, other] : [other])!),
            posterURL: poster, title: "T", categoryTitle: nil, overview: nil, ratingText: nil,
            yearText: nil, genreText: nil, pot: .recent
        )
    }

    private func xtreamSlide(logo: String?, stream: String?) -> CatalogHeroSlideModel {
        let first = CachedChannelSnapshot(streamID: "a", name: "A", kind: .series, sourceID: nil)
        let other = CachedChannelSnapshot(
            streamID: "b", name: "B", logoURL: logo, streamURL: stream, kind: .series, sourceID: nil
        )
        return CatalogHeroSlideModel(
            id: "x", target: .xtreamSeries(CatalogHeroVersions([first, other])!), posterURL: nil,
            title: "T", categoryTitle: nil, overview: nil, ratingText: nil, yearText: nil,
            genreText: nil, pot: .popular
        )
    }

    private func m3uSlide(logo: String?) -> CatalogHeroSlideModel {
        let first = CachedSeriesSnapshot(
            sourceID: nil, groupTitle: nil, seriesKey: "s1", displayTitle: "S", logoURL: nil, episodeCount: 1
        )
        let other = CachedSeriesSnapshot(
            sourceID: nil, groupTitle: nil, seriesKey: "s2", displayTitle: "S", logoURL: logo, episodeCount: 1
        )
        return CatalogHeroSlideModel(
            id: "s", target: .m3uSeries(CatalogHeroVersions([first, other])!), posterURL: nil,
            title: "T", categoryTitle: nil, overview: nil, ratingText: nil, yearText: nil,
            genreText: nil, pot: .newest
        )
    }

    private var unsafe: String { "https://bilder.example/p.jpg?token=\(Self.secret)" }

    /// Jede Variante trägt genau EIN Geheimnis an genau einem Feld.
    private var unsafeSlides: [(String, CatalogHeroSlideModel)] {
        [
            ("posterURL", movieSlide(poster: unsafe)),
            ("Film.logoURL", movieSlide(logo: unsafe)),
            ("Film.streamURL", movieSlide(stream: "https://nutzer:\(Self.secret)@h.test/v.mp4")),
            ("Film, zweite Fassung", movieSlide(logo: unsafe, second: true)),
            ("Xtream.logoURL", xtreamSlide(logo: unsafe, stream: nil)),
            ("Xtream.streamURL", xtreamSlide(logo: nil, stream: unsafe)),
            ("M3U.logoURL", m3uSlide(logo: unsafe)),
        ]
    }

    @Test func jedesAdressfeldJederZielartWirdGeprueft() {
        for (feld, slide) in unsafeSlides {
            #expect(!CatalogHeroPersistence.isPersistable([slide]), "\(feld) wurde nicht geprüft")
        }
        #expect(CatalogHeroPersistence.isPersistable([
            movieSlide(logo: "https://b.test/a.jpg", stream: "https://h.test/v.mp4", poster: "https://b.test/p.jpg"),
            xtreamSlide(logo: "https://b.test/x.jpg", stream: nil),
            m3uSlide(logo: "https://b.test/s.jpg"),
        ]))
    }

    /// Hält jedes Feld eines Schnappschusses, dessen Name auf „URL" endet, gegen `addressFields`:
    /// Ein später ergänztes Adressfeld bliebe sonst stillschweigend ungeprüft.
    @Test func addressFieldsDecktJedesUrlFeldDerSchnappschuesseAb() {
        let marker = "https://marker.test/"
        let channel = CachedChannelSnapshot(
            streamID: "a", name: "A", logoURL: marker + "logo", streamURL: marker + "stream",
            kind: .vod, sourceID: nil
        )
        let series = CachedSeriesSnapshot(
            sourceID: nil, groupTitle: nil, seriesKey: "k", displayTitle: "S",
            logoURL: marker + "logo", episodeCount: 1
        )
        func urlFields(_ value: Any) -> Set<String> {
            Set(Mirror(reflecting: value).children.compactMap { child in
                guard let label = child.label, label.hasSuffix("URL") else { return nil }
                return child.value as? String
            })
        }
        let declaredChannel = Set(channel.addressFields.compactMap { $0 })
        let declaredSeries = Set(series.addressFields.compactMap { $0 })
        #expect(urlFields(channel) == declaredChannel)
        #expect(urlFields(series) == declaredSeries)
    }

    // MARK: - An der Schreibgrenze

    private func makeStore() -> (CatalogHeroFileStore, URL) {
        let directory = FileManager.default.temporaryDirectory
            .appending(path: "catalog-hero-persist-\(UUID().uuidString)", directoryHint: .isDirectory)
        return (CatalogHeroFileStore(directoryURL: directory), directory)
    }

    @Test func keinGeheimnisErreichtJeDieDatei() async {
        for (feld, slide) in unsafeSlides {
            let (store, directory) = makeStore()
            defer { try? FileManager.default.removeItem(at: directory) }
            let key = CatalogHeroTestSupport.key()

            await #expect(throws: CatalogHeroNotPersistable.self) {
                try await store.write(slides: [slide], key: key)
            }

            let files = (try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? []
            #expect(files.isEmpty, "\(feld): Datei entstand")
            #expect(await store.read(key: key) == nil)
        }
    }

    @Test func einSauberesKopfWirdWeiterhinGeschrieben() async throws {
        let (store, directory) = makeStore()
        defer { try? FileManager.default.removeItem(at: directory) }
        let key = CatalogHeroTestSupport.key()
        let slides = [CatalogHeroTestSupport.slide("a"), movieSlide(poster: nil)]

        try await store.write(slides: slides, key: key)

        #expect(await store.read(key: key) == slides)
    }

    // MARK: - Reset-Sperre

    @Test func einLaufenderResetSperrtDasSchreibenUndDieFreigabeOeffnetEsWieder() async throws {
        let (store, directory) = makeStore()
        defer { try? FileManager.default.removeItem(at: directory) }
        let key = CatalogHeroTestSupport.key()
        let gate = ActivityQuiesce()

        try await ActivityQuiesce.$current.withValue(gate) {
            gate.engage(.resetInProgress)
            await #expect(throws: ActivityQuiesced.self) {
                try await store.write(slides: [CatalogHeroTestSupport.slide("a")], key: key)
            }
            #expect(!FileManager.default.fileExists(atPath: directory.path))

            gate.engage(.resetIncomplete)
            await #expect(throws: ActivityQuiesced.self) {
                try await store.write(slides: [CatalogHeroTestSupport.slide("a")], key: key)
            }

            gate.release()
            try await store.write(slides: [CatalogHeroTestSupport.slide("a")], key: key)
        }

        #expect(await store.read(key: key) != nil)
    }
}
