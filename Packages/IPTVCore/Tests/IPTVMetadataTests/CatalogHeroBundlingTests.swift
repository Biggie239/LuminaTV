import Foundation
import Testing
import IPTVModels
import IPTVSync
@testable import IPTVMetadata

/// B-908 P6-5-1, Plan §30.d BN1 bis BN4 und BN8: Neuzugänge gleicher Titel-Kennung werden zu einem Ziel mit mehreren
/// Fassungen gebündelt, **nach** dem Filter der ausgeblendeten Gruppen. Alle Fixtures sind erfunden.
@Suite("Katalog-Kopf · Neuzugänge gebündelt")
struct CatalogHeroBundlingTests {
    private let sourceID = UUID()
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    private func movie(_ streamID: String, group: String? = "Filme", daysAgo: Double) -> CachedChannelSnapshot {
        CachedChannelSnapshot(
            streamID: streamID, name: "Film \(streamID)", groupTitle: group, kind: .vod, sourceID: sourceID,
            providerAddedAt: now.addingTimeInterval(-daysAgo * 24 * 3600), titleKey: "t:roh"
        )
    }

    private func key(_ streamID: String) -> String { "\(sourceID.uuidString)/vod/\(streamID)" }

    private func rank(
        trending: [CatalogHeroTrendMatch] = [], recent: [CachedChannelSnapshot], hidden: Set<String> = [],
        keys: [String: String]? = nil
    ) -> [CatalogHeroCandidate] {
        if let keys {
            return CatalogHeroSelection.rank(
                trending: trending, recent: .movies(recent), isGroupHidden: { hidden.contains($0 ?? "") }, now: now,
                bundleKeys: keys
            )
        }
        return CatalogHeroSelection.rank(
            trending: trending, recent: .movies(recent), isGroupHidden: { hidden.contains($0 ?? "") }, now: now
        )
    }

    private func versions(_ candidate: CatalogHeroCandidate) -> [String] {
        guard case let .movie(versions) = candidate.target else { return [] }
        return versions.all.map(\.streamID)
    }

    private func trend(_ title: String, _ rows: [CachedChannelSnapshot]) -> CatalogHeroTrendMatch {
        CatalogHeroTrendMatch(
            entry: TrendingEntry(
                id: 7, title: title, originalTitle: nil, posterPath: "https://p/7.jpg", backdropPath: nil,
                plot: nil, year: nil, rating: nil
            ),
            resolution: .movie(rows)
        )
    }

    /// BN1: Ohne `bundleKeys` (Vorgabe leer und ausdrücklich leer) ist die Rangfolge bitgleich. Rot, wenn ohne
    /// Parameter gebündelt wird (etwa über die rohe Kennung).
    @Test func bn1WithoutKeysTheRankingIsUnchanged() {
        let rows = [movie("a", daysAgo: 1), movie("b", daysAgo: 2), movie("c", daysAgo: 3)]
        let base = rank(recent: rows)
        #expect(base.map { versions($0) } == [["a"], ["b"], ["c"]])
        #expect(rank(recent: rows, keys: [:]) == base)
        // Gleiche Kennung in den Schlüsseln, aber ohne Parameter: nichts gebündelt.
        #expect(base.count == 3)
    }

    /// BN2: Zwei Neuzugänge gleicher Kennung: ein Ziel mit zwei Fassungen, an der Stelle der neuesten.
    @Test func bn2SameKeyGivesOneTargetAtThePositionOfTheNewest() {
        let rows = [movie("a", daysAgo: 1), movie("x", daysAgo: 2), movie("b", daysAgo: 3)]
        let candidates = rank(recent: rows, keys: [key("a"): "t:1", key("b"): "t:1", key("x"): "t:2"])
        #expect(candidates.map { versions($0) } == [["a", "b"], ["x"]])
    }

    /// BN3: Ein Neuzugang, dessen Fassung schon in einem Trend-Ziel steht, fällt weg (Abgleich über die Fassungen).
    /// Rot, wenn nur über die erste Fassung verglichen wird.
    @Test func bn3ANewcomerWhoseVersionIsInATrendTargetIsDropped() {
        let rows = [movie("a", daysAgo: 1), movie("b", daysAgo: 2)]
        let candidates = rank(
            trending: [trend("Beliebt", [movie("b", daysAgo: 2)])], recent: rows,
            keys: [key("a"): "t:1", key("b"): "t:1"]
        )
        #expect(candidates.count == 1, "ein Platz für den Titel")
        #expect(candidates.first?.trendEntry != nil)
    }

    /// BN4: Eine leere Kennung bündelt nie. Rot, wenn die leere Kennung als Schlüssel gilt.
    @Test func bn4EmptyKeyNeverBundles() {
        let rows = [movie("a", daysAgo: 1), movie("b", daysAgo: 2)]
        let candidates = rank(recent: rows, keys: [key("a"): "", key("b"): ""])
        #expect(candidates.map { versions($0) } == [["a"], ["b"]])
    }

    /// BN8: Filter vor dem Bündeln: Eine Fassung in einer ausgeblendeten Gruppe steht in keinem Ziel und verbraucht
    /// keine Kennung. Rot, wenn zuerst gebündelt und danach gefiltert wird.
    @Test func bn8HiddenVersionIsInNoTarget() {
        let rows = [movie("a", group: "Weg", daysAgo: 1), movie("b", daysAgo: 2)]
        let candidates = rank(recent: rows, hidden: ["Weg"], keys: [key("a"): "t:1", key("b"): "t:1"])
        #expect(candidates.map { versions($0) } == [["b"]])
    }

    /// Dieselbe Stream-Adresse in zwei sichtbaren Gruppen ist **eine** Fassung (erste Zeile gewinnt); das Ziel hat
    /// nicht zweimal denselben Stream. Rot, wenn nach der Adresse nicht entdoppelt wird.
    @Test func theSameAddressInTwoVisibleGroupsIsOneVersion() {
        let rows = [movie("a", group: "Filme", daysAgo: 1), movie("a", group: "Kino", daysAgo: 1), movie("b", daysAgo: 2)]
        let candidates = rank(recent: rows, keys: [key("a"): "t:1", key("b"): "t:1"])
        #expect(candidates.map { versions($0) } == [["a", "b"]])
    }
}
