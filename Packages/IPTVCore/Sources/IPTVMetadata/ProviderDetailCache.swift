import Foundation
import SwiftData
import IPTVModels
import IPTVSync

/// Lokaler Cache der Anbieter-Beschreibung (`get_vod_info`), eine Zeile je (Quelle, Stream) —
/// B-822, Plan 3.5. `@ModelActor` wie `EnrichmentStore`. Geschrieben wird **nur bei Erfolg**; ein
/// Fehler erreicht diesen Typ nie.
/// Eine gespeicherte Zeile samt dem, was der Aufrufer für seine Entscheidung braucht.
public struct ProviderDetailEntry: Sendable, Equatable {
    public let metadata: ItemMetadata
    /// Noch innerhalb von `maxAge`.
    public let isFresh: Bool
    /// `false`: Die Zeile stammt von vor Besetzung und Regie (B-856).
    public let hasCredits: Bool
    /// `false`: Die Zeile stammt von vor dem Anbieter-Querbild (B-889).
    public let backdropChecked: Bool

    /// Vollständig = Besetzung und Querbild wurden schon abgefragt.
    public var isComplete: Bool { hasCredits && backdropChecked }
}

@ModelActor
public actor ProviderDetailCache {
    /// 30 Tage, wie der übrige Anreicherungs-Cache.
    public static let defaultMaxAge: TimeInterval = 30 * 24 * 60 * 60

    public static func make(modelContainer: ModelContainer) -> ProviderDetailCache {
        ProviderDetailCache(modelContainer: modelContainer)
    }

    /// Treffer, falls vorhanden und nicht älter als `maxAge`. Eine abgelaufene Zeile liefert `nil`
    /// und bleibt bis zum nächsten erfolgreichen `store` stehen.
    public func cached(
        sourceID: UUID,
        streamID: String,
        maxAge: TimeInterval = ProviderDetailCache.defaultMaxAge,
        now: Date = Date()
    ) throws -> ItemMetadata? {
        try entry(sourceID: sourceID, streamID: streamID, maxAge: maxAge, now: now)
            .flatMap { $0.isFresh ? $0.metadata : nil }
    }

    /// Die gespeicherte Zeile unabhängig von ihrem Alter (B-856).
    public func entry(
        sourceID: UUID,
        streamID: String,
        maxAge: TimeInterval = ProviderDetailCache.defaultMaxAge,
        now: Date = Date()
    ) throws -> ProviderDetailEntry? {
        guard let row = try rows(sourceID: sourceID, streamID: streamID).first else { return nil }
        return ProviderDetailEntry(
            metadata: metadata(of: row),
            isFresh: now.timeIntervalSince(row.fetchedAt) <= maxAge,
            hasCredits: row.hasCredits,
            backdropChecked: row.backdropChecked
        )
    }

    private func metadata(of row: CachedProviderDetail) -> ItemMetadata {
        ItemMetadata(
            title: row.title,
            posterURL: row.posterURL,
            plot: row.plot,
            year: row.year,
            // Auch Zeilen von vor der Regel (roh gespeichert) zeigen nur eine Nachkommastelle.
            rating: ProviderRating.normalized(row.rating),
            genre: row.genre,
            durationSeconds: row.durationSeconds,
            tmdbID: row.providerTMDBID,
            cast: row.cast,
            director: row.director,
            providerBackdropURL: row.backdropURL
        )
    }

    /// B-889: Die gespeicherte Querbild-Adresse des Anbieters, unabhängig vom Alter der Zeile und
    /// ohne Netz. `nil` für Unbekanntes oder wenn der Anbieter keines liefert.
    public func knownBackdropURL(sourceID: UUID, streamID: String) -> String? {
        guard let url = (try? rows(sourceID: sourceID, streamID: streamID))?.first?.backdropURL,
              !url.isEmpty else { return nil }
        return url
    }

    /// Schreibt eine erfolgreiche Antwort — über die Quellen-Schreibgrenze des Katalog-Repositories
    /// (`storeProviderDetail`): Gehört die Quelle nicht mehr, wirft der Aufruf
    /// `ImportError.sourceRemoved` und speichert nichts. Hält die Eindeutigkeit je (Quelle, Stream)
    /// dort selbst.
    public func store(
        _ metadata: ItemMetadata,
        sourceID: UUID,
        streamID: String,
        fetchedAt: Date = Date()
    ) async throws {
        let repository = ChannelCacheRepository.make(modelContainer: modelContainer)
        try await repository.storeProviderDetail(
            ProviderDetailDTO(
                title: metadata.title, posterURL: metadata.posterURL, plot: metadata.plot,
                rating: metadata.rating, genre: metadata.genre, year: metadata.year,
                durationSeconds: metadata.durationSeconds, providerTMDBID: metadata.tmdbID,
                cast: metadata.cast, director: metadata.director,
                backdropURL: metadata.providerBackdropURL
            ),
            sourceID: sourceID, streamID: streamID, fetchedAt: fetchedAt
        )
    }

    private func rows(sourceID: UUID, streamID: String) throws -> [CachedProviderDetail] {
        try modelContext.fetch(FetchDescriptor<CachedProviderDetail>(
            predicate: #Predicate { $0.sourceID == sourceID && $0.streamID == streamID }
        ))
    }
}
