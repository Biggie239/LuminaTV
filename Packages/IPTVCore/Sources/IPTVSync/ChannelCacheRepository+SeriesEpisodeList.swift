import Foundation
import SwiftData
import IPTVModels

extension ChannelCacheRepository {
    /// Höchstens so viele Serien-Listen bleiben gespeichert; darüber fliegt die älteste
    /// (`fetchedAt`) zuerst heraus (B-823).
    public static let seriesEpisodeListCapacity = 200

    /// Schreibt die Folgenliste einer erfolgreich geladenen Serie — **unter derselben
    /// Schreibgrenze wie `removeAll(sourceID:)`** (Muster `storeProviderDetail`): Tabellen-Tor
    /// geteilt, Quellen-Tor exklusiv, im Schreibkontext erneut prüfen, ob die Quelle lebt
    /// (`ImportError.sourceRemoved`, nichts wird gespeichert), dann Upsert und Verdrängung im
    /// selben Vorgang. Die Netzarbeit bleibt außerhalb. Nicht reentrant.
    ///
    /// **Der jüngere Ladeauftrag gewinnt** (B-908 P4c-1, A3): Mit `requestedAt` schreibt der Vorgang nur, wenn kein
    /// Eintrag derselben Quelle und Serie mit jüngerem `requestedAt` steht (Vergleich und Setzen in einem Schritt,
    /// unter der Schreibgrenze). Einträge ohne Wert gelten als älter. Ohne `requestedAt` wird wie bisher geschrieben.
    /// - Returns: ob geschrieben wurde.
    @discardableResult
    public func storeSeriesEpisodeList(
        _ payload: SeriesEpisodeListPayload, sourceID: UUID, seriesID: String,
        fetchedAt: Date = Date(), requestedAt: Date? = nil
    ) async throws -> Bool {
        let data = try JSONEncoder().encode(payload)
        // **Exklusiv am Tabellen-Tor, nicht geteilt:** Der Deckel zählt quellenübergreifend. Zwei
        // Schreiber verschiedener Quellen (je eigener Repository-Aktor, nur je eigenes Quellen-Tor)
        // sähen sonst beide 199 Zeilen und ließen 201 stehen. Der Vorgang ist kurz (Upsert, Zählung,
        // Verdrängung, Save); die Reihenfolge Tabellen-Tor, dann Quellen-Tor bleibt wie bei den
        // Nachbarn, Löschung und Reset laufen unverändert hinter bzw. vor ihm.
        return try await CacheTableMutationGate.withExclusiveAccess {
            try await SourceWriteGate.withExclusiveAccess(sourceID: sourceID, on: sourceWriteGate) {
                try requireSourceRow(sourceID)
                let existing = try modelContext.fetch(FetchDescriptor<CachedSeriesEpisodeList>(
                    predicate: #Predicate { $0.sourceID == sourceID && $0.seriesID == seriesID }
                ))
                if let requestedAt, existing.contains(where: { ($0.requestedAt ?? .distantPast) > requestedAt }) {
                    return false
                }
                let row = existing.first
                    ?? CachedSeriesEpisodeList(sourceID: sourceID, seriesID: seriesID)
                for duplicate in existing.dropFirst() { modelContext.delete(duplicate) }
                row.payload = data
                row.payloadVersion = CachedSeriesEpisodeList.currentPayloadVersion
                row.fetchedAt = fetchedAt
                row.requestedAt = requestedAt
                if existing.isEmpty { modelContext.insert(row) }
                let displaced = try evictOldestSeriesEpisodeLists(keeping: sourceID, seriesID: seriesID)
                try modelContext.saveUnlessResetting()
                for id in displaced { CatalogRevision.shared.touch(sourceID: id) }
                return true
            }
        }
    }

    /// Räumt die ältesten Zeilen ab, bis mit der soeben geschriebenen höchstens
    /// `seriesEpisodeListCapacity` bleiben. Die geschriebene Zeile selbst bleibt immer stehen.
    private func evictOldestSeriesEpisodeLists(keeping sourceID: UUID, seriesID: String) throws -> Set<UUID> {
        var others = FetchDescriptor<CachedSeriesEpisodeList>(
            predicate: #Predicate { !($0.sourceID == sourceID && $0.seriesID == seriesID) },
            sortBy: [SortDescriptor(\.fetchedAt)]
        )
        let otherCount = try modelContext.fetchCount(others)
        let excess = otherCount + 1 - Self.seriesEpisodeListCapacity
        guard excess > 0 else { return [] }
        others.fetchLimit = excess
        var displaced = Set<UUID>()
        for old in try modelContext.fetch(others) {
            if old.sourceID != sourceID { displaced.insert(old.sourceID) }
            modelContext.delete(old)
        }
        return displaced
    }

    /// Räumt die Listen einer Quelle (Teil von `removeAllLocked`).
    func removeSeriesEpisodeLists(sourceID: UUID) throws {
        try modelContext.delete(model: CachedSeriesEpisodeList.self, where: #Predicate { $0.sourceID == sourceID })
    }
}
