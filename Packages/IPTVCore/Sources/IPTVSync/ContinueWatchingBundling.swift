import Foundation

/// B-511: Serien-Identität eines Weiterschauen-Eintrags — quellengebunden und variantensicher
/// (B-511).
/// M3U: `(sourceID, gefaltete Gruppe, seriesKey)` — die B-463-Identität aus dem Kanal-Cache.
/// Xtream: `(sourceID, nil, episodeSeriesTitle)` — dieselbe Identität wie das Tap-Routing;
/// gleichnamige Xtream-Serien einer Quelle bündeln (dokumentierte Grenze, wie das Routing).
public struct ContinueWatchingSeriesIdentity: Hashable, Sendable {
    public let sourceID: UUID
    public let groupTitle: String?
    public let seriesKey: String

    public init(sourceID: UUID, groupTitle: String?, seriesKey: String) {
        self.sourceID = sourceID
        self.groupTitle = groupTitle
        self.seriesKey = seriesKey
    }
}

/// Pure Bündelungsregel: Die Eingabe ist die Weiterschauen-Reihenfolge („jüngster zuerst") —
/// je Serien-Identität bleibt der ERSTE Eintrag, `nil`-Identitäten (Filme, Live, Episoden
/// ohne Ableitung) bleiben alle, die Reihenfolge bleibt erhalten.
public enum ContinueWatchingBundling {
    public static func keptIndices(of identities: [ContinueWatchingSeriesIdentity?]) -> [Int] {
        var seen = Set<ContinueWatchingSeriesIdentity>()
        var kept: [Int] = []
        for (index, identity) in identities.enumerated() {
            if let identity {
                guard seen.insert(identity).inserted else { continue }
            }
            kept.append(index)
        }
        return kept
    }
}
