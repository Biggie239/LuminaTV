import Foundation
import SwiftData
import IPTVModels

/// Der atomare CloudKit-Wert einer Entdecken-Auswahl.
///
/// Liste und Änderungszeitpunkt liegen zusammen in genau einem `Data`-Feld der Quelle. Dadurch
/// kann der CloudKit-Spiegel niemals die Reihenfolge aus einer Änderung mit der Liste einer
/// anderen Änderung kombinieren. Eine unbekannte Version wird nicht als heutiger Wert gelesen.
public enum SyncedDiscoverGroupSelectionPayload {
    public struct Value: Sendable, Equatable {
        public let groupTitles: [String?]
        /// Nur Dokument des Pakets. Den Konflikt entscheidet CloudKit am ganzen `Data`-Feld,
        /// nicht dieser Zeitstempel.
        public let changedAt: Date
    }

    private struct Envelope: Codable {
        static let currentVersion = 1

        let version: Int
        let entries: [String?]
        let changedAt: Date
    }

    public static func encode(groupTitles: [String?], changedAt: Date) throws -> Data {
        try JSONEncoder().encode(Envelope(
            version: Envelope.currentVersion,
            entries: groupTitles,
            changedAt: changedAt
        ))
    }

    public static func decode(_ data: Data) -> Value? {
        guard let envelope = try? JSONDecoder().decode(Envelope.self, from: data),
            envelope.version == Envelope.currentVersion
        else { return nil }
        return Value(groupTitles: envelope.entries, changedAt: envelope.changedAt)
    }

    /// Liest ein vorhandenes Paket als Auswahlstand. Unbekannte Versionen werden bewusst leer
    /// gelesen, nie als Anlass für den lokalen Fallback — sonst würde ein älterer Build den
    /// neueren Cloud-Wert überschreiben.
    public static func listState(from data: Data) -> DiscoverGroupSelectionListState {
        guard let payload = decode(data) else {
            return .selected(groupTitles: [])
        }
        return .selected(groupTitles: DiscoverGroupSelectionListPersistence.canonicalized(
            payload.groupTitles, limit: DiscoverRailLimit.perKind
        ))
    }
}

/// Actor-isolierter Lese- und Schreibpfad für die synchronisierte Kategorienwahl.
@ModelActor
public actor DiscoverGroupSelectionRepository {
    public static func make(modelContainer: ModelContainer) -> Self {
        Self(modelContainer: modelContainer)
    }

    /// Liest CloudKit/SwiftData als Autorität. Solange das neue Feld fehlt, bleibt die frühere
    /// gerätelokale Wahl ein reiner Lesefallback. Sie wird erst durch eine bewusste Nutzeränderung
    /// via `setList` synchronisiert; so kann kein verzögert eintreffender Cloud-Wert von einer
    /// automatischen Migration überschrieben werden.
    public func storedList(
        sourceID: UUID,
        kind: ChannelKind,
        legacy: DiscoverGroupSelectionListState
    ) throws -> DiscoverGroupSelectionListState {
        guard let source = try source(id: sourceID) else { return .unset }
        if let data = selectionData(on: source, kind: kind) {
            return SyncedDiscoverGroupSelectionPayload.listState(from: data)
        }
        return legacy
    }

    public func setList(
        _ groupTitles: [String?],
        sourceID: UUID,
        kind: ChannelKind,
        changedAt: Date = .now
    ) async throws {
        try await SourceWriteGate.withExclusiveAccess(
            sourceID: sourceID, on: .syncedUserData
        ) {
            guard let source = try source(id: sourceID) else { return }
            let canonical = DiscoverGroupSelectionListPersistence.canonicalized(
                groupTitles, limit: DiscoverRailLimit.perKind
            )
            if let existingData = selectionData(on: source, kind: kind),
                SyncedDiscoverGroupSelectionPayload.decode(existingData)?.groupTitles == canonical {
                return
            }
            try write(canonical, to: source, kind: kind, changedAt: changedAt)
        }
    }

    private func source(id: UUID) throws -> Source? {
        try modelContext.fetch(FetchDescriptor<Source>(predicate: #Predicate { $0.id == id })).first
    }

    private func selectionData(on source: Source, kind: ChannelKind) -> Data? {
        switch kind {
        case .vod: source.discoverVODSelectionData
        case .series: source.discoverSeriesSelectionData
        case .live: nil
        }
    }

    private func write(
        _ groupTitles: [String?], to source: Source, kind: ChannelKind, changedAt: Date
    ) throws {
        let data = try SyncedDiscoverGroupSelectionPayload.encode(
            groupTitles: groupTitles, changedAt: changedAt
        )
        switch kind {
        case .vod: source.discoverVODSelectionData = data
        case .series: source.discoverSeriesSelectionData = data
        case .live: return
        }
        try modelContext.saveUnlessResetting()
    }
}
