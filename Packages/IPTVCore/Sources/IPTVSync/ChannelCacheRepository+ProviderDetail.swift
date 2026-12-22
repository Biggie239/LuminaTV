import Foundation
import SwiftData
import IPTVModels

/// Die Felder einer Anbieter-Beschreibung (`get_vod_info`) als Wert, den das Repository
/// schreibt. Eigener Typ, weil `ItemMetadata` in `IPTVMetadata` lebt und dieses Modul nicht
/// von dort abhängen darf. B-822 PR 4.
public struct ProviderDetailDTO: Sendable, Equatable {
    public let title: String?
    public let posterURL: String?
    public let plot: String?
    public let rating: String?
    public let genre: String?
    public let year: Int?
    public let durationSeconds: Int?
    public let providerTMDBID: Int?
    public let cast: String?
    public let director: String?
    public let backdropURL: String?

    public init(
        title: String?, posterURL: String?, plot: String?, rating: String?, genre: String?,
        year: Int?, durationSeconds: Int?, providerTMDBID: Int?,
        cast: String? = nil, director: String? = nil,
        backdropURL: String? = nil
    ) {
        self.title = title
        self.posterURL = posterURL
        self.plot = plot
        self.rating = rating
        self.genre = genre
        self.year = year
        self.durationSeconds = durationSeconds
        self.providerTMDBID = providerTMDBID
        self.cast = cast
        self.director = director
        self.backdropURL = backdropURL
    }
}

extension ChannelCacheRepository {
    /// Schreibt eine erfolgreiche Anbieter-Antwort — **unter derselben Schreibgrenze wie
    /// `removeAll(sourceID:)`** (B-822 PR 4).
    ///
    /// Die Netzantwort kann Minuten nach der Anfrage eintreffen. Wurde die Quelle inzwischen
    /// gelöscht, darf sie keine Zeile mehr anlegen, die niemand räumt. Deshalb: Tore in der
    /// Reihenfolge der Nachbarn (Tabellen-Tor geteilt, dann Quellen-Tor exklusiv), im
    /// Schreibkontext erneut prüfen, ob die Quelle lebt (`requireSourceRow`, sonst
    /// `ImportError.sourceRemoved` und nichts wird gespeichert), dann Upsert. Läuft der Schreiber
    /// vor der Löschung, nimmt `removeAll` die Zeile mit.
    ///
    /// Die Netzarbeit bleibt außerhalb: Das Tor wird erst für diesen kurzen Upsert betreten.
    /// Nicht reentrant — diese Methode ruft keine andere getorte Methode.
    public func storeProviderDetail(
        _ detail: ProviderDetailDTO, sourceID: UUID, streamID: String, fetchedAt: Date = Date()
    ) async throws {
        try await CacheTableMutationGate.withSharedAccess {
            try await SourceWriteGate.withExclusiveAccess(sourceID: sourceID, on: sourceWriteGate) {
                try requireSourceRow(sourceID)
                let existing = try modelContext.fetch(FetchDescriptor<CachedProviderDetail>(
                    predicate: #Predicate { $0.sourceID == sourceID && $0.streamID == streamID }
                ))
                let row = existing.first ?? CachedProviderDetail(sourceID: sourceID, streamID: streamID)
                for duplicate in existing.dropFirst() { modelContext.delete(duplicate) }
                row.title = detail.title
                row.posterURL = detail.posterURL
                row.plot = detail.plot
                row.rating = detail.rating
                row.genre = detail.genre
                row.year = detail.year
                row.durationSeconds = detail.durationSeconds
                row.providerTMDBID = detail.providerTMDBID
                row.cast = detail.cast
                row.director = detail.director
                row.hasCredits = true
                row.backdropURL = detail.backdropURL
                row.backdropChecked = true
                row.fetchedAt = fetchedAt
                if existing.isEmpty { modelContext.insert(row) }
                try modelContext.saveUnlessResetting()
            }
        }
    }
}
