import Foundation
import Testing
import IPTVModels
@testable import IPTVMetadata

/// B-908 P6-5-1, Plan §30.b E: Die Betriebsart der Titel-Listen gehört in den dauerhaften Schlüssel des Kopfes. Das Feld
/// ist optional wie `lockFingerprint`: Das Dateiformat bleibt, alte Dateien bleiben lesbar.
@Suite("CatalogHeroCacheKey · Titel-Bündelung")
struct CatalogHeroTitleBundlingKeyTests {
    private let sourceID = UUID()
    private let generation = UUID()

    private func key(titleBundling: Bool?, trend: Date? = Date(timeIntervalSince1970: 1_000)) -> CatalogHeroCacheKey {
        CatalogHeroCacheKey(
            sourceID: sourceID, kind: .vod, catalogGeneration: generation, derivationVersion: 0, trendFetchedAt: trend,
            contentLanguage: "de-DE", hiddenGroups: [], startGroups: "\u{0}", allowsArtwork: true,
            allowsInformation: true, hasAPIKey: false, titleBundling: titleBundling
        )
    }

    /// Ein anderer Wert des Feldes ist nie „frisch“. Rot, wenn das Feld nicht in der Gleichheit steht.
    @Test func theModeMakesAnotherKey() {
        #expect(key(titleBundling: nil) != key(titleBundling: true))
        #expect(CatalogHeroCacheKey.staleness(stored: key(titleBundling: nil), current: key(titleBundling: true)) == .hard)
    }

    /// **Eine Negativliste** (`withoutTrend`): Weicht außer der Trendliste auch die Betriebsart ab, ist es `hard`, nie
    /// `trendOnly`. Rot, wenn `withoutTrend` das Feld nicht mitnimmt (der Bau bricht dort nicht, der Parameter hat einen
    /// Vorgabewert).
    @Test func withoutTrendKeepsTheMode() {
        let stored = key(titleBundling: nil, trend: Date(timeIntervalSince1970: 1_000))
        let current = key(titleBundling: true, trend: Date(timeIntervalSince1970: 2_000))
        #expect(CatalogHeroCacheKey.staleness(stored: stored, current: current) == .hard)
        // Gegenprobe: gleiche Betriebsart, nur die Trendliste weicht ab.
        #expect(CatalogHeroCacheKey.staleness(
            stored: key(titleBundling: true, trend: Date(timeIntervalSince1970: 1_000)), current: current
        ) == .trendOnly)
    }

    /// Eine Datei aus der Zeit vor dem Feld bleibt lesbar und gleicht bei ausgeschalteter Betriebsart bitgleich.
    @Test func anOldFileWithoutTheFieldStaysReadable() throws {
        let current = key(titleBundling: nil)
        let data = try JSONEncoder().encode(current)
        var object = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        #expect(object["titleBundling"] == nil, "ausgeschaltet schreibt kein Feld")
        object["titleBundling"] = nil
        let old = try JSONSerialization.data(withJSONObject: object)
        let decoded = try JSONDecoder().decode(CatalogHeroCacheKey.self, from: old)
        #expect(decoded == current)
        #expect(CatalogHeroCacheKey.staleness(stored: decoded, current: current) == .fresh)
    }

    @Test func theModeSurvivesTheFile() throws {
        let on = key(titleBundling: true)
        let decoded = try JSONDecoder().decode(CatalogHeroCacheKey.self, from: JSONEncoder().encode(on))
        #expect(decoded == on)
        #expect(decoded.titleBundling == true)
    }
}
