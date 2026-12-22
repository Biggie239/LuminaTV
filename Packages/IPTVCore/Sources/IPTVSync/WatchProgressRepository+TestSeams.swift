import Foundation
import SwiftData
import IPTVModels

/// Prüfnähte der Fortschrittszeilen (nur Tests), aus `WatchProgressRepository.swift` ausgelagert (Dateilänge, B-908 P5a).
extension WatchProgressRepository {
    /// Test-Seam (intern): Anzahl Treffer für die Duplikat-/Upsert-Prüfung.
    func matchCount(streamID: String, sourceID: UUID, kind: ChannelKind) throws -> Int {
        try matches(streamID: streamID, sourceID: sourceID, kind: kind).count
    }

    /// Test-Seam (intern, Muster `FavoriteRepository.insertForTest`): direktes Einfügen, um
    /// CloudKit-Duplikate mit kontrolliertem `updatedAt`/`positionSeconds` zu simulieren, die im
    /// Produktionscode nur durch Sync-Konflikte entstehen.
    func insertForTest(_ row: WatchProgress) throws {
        modelContext.insert(row)
        try modelContext.saveUnlessResetting()
    }
}
