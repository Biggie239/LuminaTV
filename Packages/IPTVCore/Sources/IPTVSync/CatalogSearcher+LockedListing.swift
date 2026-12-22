import Foundation
import SwiftData
import IPTVModels

/// Lesewege der Unterseite „Gesperrte Sender" der Seite „Inhalt" (B-876 PR 8, seit B-906 PR D/E). Der Weg
/// läuft nur in einer **offenen Sitzung** und liefert eine fertige Auskunft über genau die übergebenen
/// Einträge — keine Ausschlussmenge, keine Zeilen, die gefiltert werden müssten. Die Auskunft entsteht
/// in der Konsistenz-Klammer der Zeilen, die sie beantwortet (Generationsmodell, PR 7). Die veralteten
/// Kategorie-Sperren (vormals `staleLockedGroups`) berechnet seit B-906 `ContentOverviewComposer`.
extension CatalogSearcher {
    /// Die Namen einzeln gesperrter Sender für die Verwaltungsliste. Je Quelle eine Klammer, darin je
    /// Sender ein indexgestützter Punktabruf (Quelle, Art, Kennung) — höchstens `maxEntries` Stück.
    /// Ein Sender, den der Katalog nicht mehr kennt, fehlt im Ergebnis; die Liste zeigt ihn dann mit
    /// seiner Kennung und lässt ihn entsperren.
    public func lockedChannelNames(_ keys: [LockedChannelKey]) throws -> [LockedChannelKey: String] {
        var names: [LockedChannelKey: String] = [:]
        let scopes = Set(keys.map { ScopeKey(sourceID: $0.sourceID, kind: $0.kind) })
        for scope in scopes {
            let found: [LockedChannelKey: String] = try ChannelFetch.readConsistently(
                sourceID: scope.sourceID, kind: scope.kind, in: modelContext
            ) { generation in
                let channelScope = ChannelFetch.Scope(
                    sourceID: scope.sourceID, kind: scope.kind, activeGeneration: generation
                )
                var result: [LockedChannelKey: String] = [:]
                for key in keys where key.sourceID == scope.sourceID && key.kind == scope.kind {
                    var descriptor = ChannelFetch.allByStreamID(streamID: key.streamID, scope: channelScope)
                    descriptor.fetchLimit = 1
                    if let row = try modelContext.fetch(descriptor).first { result[key] = row.name }
                }
                return result
            }
            names.merge(found) { first, _ in first }
        }
        return names
    }

    private struct ScopeKey: Hashable {
        let sourceID: UUID
        let kind: ChannelKind
    }
}
