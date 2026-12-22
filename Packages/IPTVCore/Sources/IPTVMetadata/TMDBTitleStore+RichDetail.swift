// B-902: reiche Angaben im TMDB-Cache — Muster `TitleEnrichmentStore+RichDetail`.
import Foundation
import SwiftData
import IPTVModels

extension TMDBTitleStore {
    /// Eigene Uhr: Poster-/Namens-Schreibvorgänge dürfen die Haltbarkeit nicht verlängern.
    struct RichPayload: Codable {
        let version: Int
        let fetchedAt: Date
        let detail: TMDBRichDetail
    }

    /// 1: erste TMDB-Fassung (B-902).
    static let richPayloadVersion = 1

    /// Reiche Angaben einer TMDB-Nummer (Muster `TitleEnrichmentStore.cachedRichDetail`): eigene
    /// Haltbarkeit und gebunden an `CachedSourceMeta.lastRefreshedAt` der Quelle.
    public func cachedRichDetail(
        tmdbID: Int, mediaType: TitleMediaType, sourceID: UUID?, now: Date = Date()
    ) throws -> TMDBRichDetail? {
        guard let data = try existingRow(tmdbID: tmdbID, mediaType: mediaType)?.richPayload,
              let payload = try? JSONDecoder().decode(RichPayload.self, from: data),
              payload.version == Self.richPayloadVersion,
              payload.fetchedAt <= now,
              now.timeIntervalSince(payload.fetchedAt) <= Self.defaultMaxAge,
              try sourceRefreshDate(sourceID) <= payload.fetchedAt else { return nil }
        return payload.detail
    }

    /// Der lokale Quellenstempel kommt aus einem frischen Kontext: Ein anderer Import-Aktor kann
    /// ihn seit dem letzten Besuch geändert haben. Keine CloudKit-Zeit und keine Sitzungszahl.
    func sourceRefreshDate(_ sourceID: UUID?) throws -> Date {
        guard let sourceID else { return .distantPast }
        let context = ModelContext(modelContainer)
        var descriptor = FetchDescriptor<CachedSourceMeta>(
            predicate: #Predicate { $0.sourceID == sourceID },
            sortBy: [SortDescriptor(\.lastRefreshedAt, order: .reverse)]
        )
        descriptor.fetchLimit = 1
        return try context.fetch(descriptor).first?.lastRefreshedAt ?? .distantPast
    }

    /// Ein Titel ist quellenübergreifend identisch. Ein nach der Aktualisierung von Quelle A
    /// geholter Stand darf deshalb auch Quelle B bedienen. Deren spätere Aktualisierung macht ihn
    /// wieder ungültig. Ein während des Abrufs abgeschlossener Import verwirft den alten Abruf.
    ///
    /// - Returns: `false`, wenn der Abruf durch eine Quellen-Aktualisierung überholt ist. Dann darf
    ///   ihn auch der Aufrufer nicht anzeigen; Frische-Entscheidung und Rückmeldung liegen deshalb in
    ///   diesem einen Aufruf.
    @discardableResult
    func storeRichDetail(
        _ detail: TMDBRichDetail, tmdbID: Int, mediaType: TitleMediaType,
        sourceID: UUID?, fetchedAt: Date
    ) throws -> Bool {
        try Task.checkCancellation()
        guard try sourceRefreshDate(sourceID) <= fetchedAt else { return false }
        let row: CachedTMDBTitle
        if let existing = try existingRow(tmdbID: tmdbID, mediaType: mediaType) {
            row = existing
            if let data = row.richPayload,
               let old = try? JSONDecoder().decode(RichPayload.self, from: data),
               old.version == Self.richPayloadVersion, old.fetchedAt > fetchedAt { return true }
        } else {
            row = CachedTMDBTitle(tmdbID: tmdbID, mediaTypeRawValue: mediaType.rawValue)
            modelContext.insert(row)
        }
        row.richPayload = try JSONEncoder().encode(RichPayload(version: Self.richPayloadVersion, fetchedAt: fetchedAt, detail: detail))
        try modelContext.saveUnlessResetting()
        return true
    }
}
