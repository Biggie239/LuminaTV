import Foundation
import Testing
import IPTVModels
import IPTVSync
@testable import IPTVMetadata

@Suite("CatalogHeroCacheKey")
struct CatalogHeroCacheKeyTests {
    @Test func gleichheitHaengtNichtVonDerReihenfolgeDerAusgeblendetenGruppenAb() {
        let sourceID = UUID()
        let generation = UUID()
        let date = Date()
        let a = CatalogHeroTestSupport.key(
            sourceID: sourceID, generation: generation, trendFetchedAt: date,
            hiddenGroups: ["Zeta", CatalogHeroCacheKey.noGroupSentinel, "Alpha"]
        )
        let b = CatalogHeroTestSupport.key(
            sourceID: sourceID, generation: generation, trendFetchedAt: date,
            hiddenGroups: ["Alpha", "Zeta", CatalogHeroCacheKey.noGroupSentinel, "Alpha"]
        )

        #expect(a == b)
        #expect(a.hiddenGroups == b.hiddenGroups)
        #expect(a.hiddenGroups == a.hiddenGroups.sorted())
    }

    @Test func eineAndereAusblendungIstEinAndererSchluessel() {
        let sourceID = UUID()
        let generation = UUID()
        let date = Date()
        let ohne = CatalogHeroTestSupport.key(sourceID: sourceID, generation: generation, trendFetchedAt: date)
        let mit = CatalogHeroTestSupport.key(
            sourceID: sourceID, generation: generation, trendFetchedAt: date, hiddenGroups: ["Alpha"]
        )

        #expect(ohne != mit)
    }

    @Test func nurDieAusblendungenDieserQuelleUndArtGehenInDenSchluessel() {
        let sourceID = UUID()
        let keys: Set<HiddenGroupKey> = [
            HiddenGroupKey(sourceID: sourceID, kind: .vod, groupTitle: "Alpha"),
            HiddenGroupKey(sourceID: sourceID, kind: .vod, groupTitle: nil),
            HiddenGroupKey(sourceID: sourceID, kind: .series, groupTitle: "Serie"),
            HiddenGroupKey(sourceID: UUID(), kind: .vod, groupTitle: "Fremd"),
        ]

        let hidden = CatalogHeroCacheKey.hiddenGroups(in: keys, sourceID: sourceID, kind: .vod)

        #expect(Set(hidden) == ["Alpha", CatalogHeroCacheKey.noGroupSentinel])
    }

    @Test func keinFilterUndLeereStartListeSindUnterscheidbar() {
        let keinFilter = CatalogHeroCacheKey.startGroups(from: nil)
        let leer = CatalogHeroCacheKey.startGroups(from: [])
        let ohneGruppe = CatalogHeroCacheKey.startGroups(from: [nil])
        let leererTitel = CatalogHeroCacheKey.startGroups(from: [""])

        #expect(keinFilter != leer)
        #expect(leer != ohneGruppe)
        #expect(ohneGruppe == leererTitel)
        #expect(CatalogHeroCacheKey.startGroups(from: ["A", "B"]) != CatalogHeroCacheKey.startGroups(from: ["B", "A"]))
    }

    @Test func schluesselUeberlebtDenCodableRueckwegExakt() throws {
        // Mit Sekundenbruchteilen: ein abgeschnittenes Datum träfe die Datei nie wieder.
        let key = CatalogHeroTestSupport.key(
            trendFetchedAt: Date(timeIntervalSince1970: 1_700_000_000.123_456),
            hiddenGroups: ["Alpha", CatalogHeroCacheKey.noGroupSentinel]
        )

        let decoded = try JSONDecoder().decode(CatalogHeroCacheKey.self, from: JSONEncoder().encode(key))

        #expect(decoded == key)
    }

    /// B-876 PR 7a: Eine Datei aus der Zeit vor dem Sperr-Abdruck bleibt lesbar und gilt als offener
    /// Kopf (`lockFingerprint == nil`) — kein Wurf, kein Verlust der Datei.
    @Test func alteDateiOhneSperrAbdruckBleibtLesbar() throws {
        let key = CatalogHeroTestSupport.key()
        var json = try #require(
            try JSONSerialization.jsonObject(with: JSONEncoder().encode(key)) as? [String: Any]
        )
        json["lockFingerprint"] = nil
        let legacy = try JSONSerialization.data(withJSONObject: json)

        let decoded = try JSONDecoder().decode(CatalogHeroCacheKey.self, from: legacy)

        #expect(decoded == key)
        #expect(decoded.lockFingerprint == nil)
    }

    @Test func slideModellMitMehrerenFassungenJeZielartUeberlebtDenRueckweg() throws {
        let fassungen = [
            CatalogHeroTestSupport.channel("a", group: "EN"),
            CatalogHeroTestSupport.channel("a2", group: "DE"),
        ]
        let serie = CachedSeriesSnapshot(
            sourceID: UUID(), groupTitle: "Serien", seriesKey: "s1", displayTitle: "Serie",
            logoURL: nil, episodeCount: 8, firstSeenAt: Date(timeIntervalSince1970: 1_700_000_000.5),
            plot: "Handlung"
        )
        let slides = [
            CatalogHeroTestSupport.slide("a", versions: fassungen),
            CatalogHeroSlideModel(
                id: "x", target: .xtreamSeries(CatalogHeroVersions(fassungen)!), posterURL: nil,
                title: "Xtream", categoryTitle: nil, overview: nil, ratingText: nil,
                yearText: nil, genreText: "Drama", pot: .newest
            ),
            CatalogHeroSlideModel(
                id: "m", target: .m3uSeries(CatalogHeroVersions([serie, serie])!), posterURL: "p",
                title: "M3U", categoryTitle: "Serien", overview: "o", ratingText: "8",
                yearText: "2020", genreText: nil, pot: .recentAndPopular
            ),
        ]

        let decoded = try JSONDecoder().decode(
            [CatalogHeroSlideModel].self, from: JSONEncoder().encode(slides)
        )

        #expect(decoded == slides)
        guard case let .movie(versions) = decoded[0].target else {
            Issue.record("Erstes Ziel ist kein Film")
            return
        }
        #expect(versions.all.map(\.streamID) == ["a", "a2"])
        guard case let .m3uSeries(serienFassungen) = decoded[2].target else {
            Issue.record("Drittes Ziel ist keine M3U-Serie")
            return
        }
        #expect(serienFassungen.hasMultipleVersions)
    }
}

extension CatalogHeroCacheKeyTests {
    @Test func eineAndereAbleitungsversionIstEinAndererSchluessel() {
        let sourceID = UUID()
        let generation = UUID()
        let date = Date()
        let alt = CatalogHeroTestSupport.key(
            sourceID: sourceID, kind: .series, generation: generation, trendFetchedAt: date, derivationVersion: 3
        )
        let neu = CatalogHeroTestSupport.key(
            sourceID: sourceID, kind: .series, generation: generation, trendFetchedAt: date, derivationVersion: 5
        )

        #expect(alt != neu)
    }
}
