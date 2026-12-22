import Foundation
import SwiftData
import IPTVMetadata
import IPTVModels
import IPTVSync

extension HomeContent {
    /// **Der Memo bleibt sperrfrei, die Anzeige weist neu nach** (B-876 PR 7b, H4): Unter greifender Sperre
    /// werden die Fassungen aller Treffer gebündelt in einer Klammer je Quelle und Art gegen die heutige
    /// Generation und den Sperrstand geprüft. Ein Treffer ohne erlaubte Fassung fehlt; ein Lesefehler
    /// lässt die Reihe leer (fail-closed). Ohne greifende Sperre kommt die Eingabe unverändert zurück.
    func provenMatches(
        _ matches: [CatalogHeroTrendMatch], sourceID: UUID, locks: ContentLockSnapshot
    ) -> [CatalogHeroTrendMatch] {
        guard locks.isEnforcing else { return matches }
        guard let proven = try? TrendingResolution.proven(
            matches.map(\.resolution), in: modelContext, sourceID: sourceID, locks: locks
        ) else { return [] }
        return zip(matches, proven).compactMap { match, resolution in
            if case .miss = resolution { return nil }
            return CatalogHeroTrendMatch(entry: match.entry, resolution: resolution)
        }
    }
}
