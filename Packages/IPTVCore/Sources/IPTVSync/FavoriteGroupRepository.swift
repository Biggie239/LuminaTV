import Foundation
import SwiftData
import IPTVModels

/// Schlüssel einer als Favorit markierten Kategorie — Set-Element für das Stern-Flag in
/// `ChannelCacheRepository.groups` (Spiegel von `HiddenGroupKey`).
public struct FavoriteGroupKey: Sendable, Hashable {
    public let sourceID: UUID
    public let kind: ChannelKind
    /// `nil` = „Ohne Gruppe"-Bucket.
    public let groupTitle: String?

    public init(sourceID: UUID, kind: ChannelKind, groupTitle: String?) {
        self.sourceID = sourceID
        self.kind = kind
        self.groupTitle = groupTitle
    }
}

/// Schreibseite der Kategorie-Favoriten (B-834) — die UI liest via `@Query` bzw. über das
/// `isFavorite`-Flag der `ChannelGroupSummary`. Wie bei `HiddenGroupRepository` kann CloudKit
/// Duplikate erzeugen (Regel 5): `favorite` ist idempotent, `unfavorite` löscht ALLE Treffer.
/// Bewusst KEIN `toggle` — die UI kennt den Zielzustand und schreibt ihn explizit; ein Toggle
/// kippte bei zwei Geräten mit altem Stand in den falschen Zustand.
@ModelActor
public actor FavoriteGroupRepository {
    /// Öffentlicher Konstruktor (Muster `HiddenGroupRepository.make`).
    public static func make(modelContainer: ModelContainer) -> FavoriteGroupRepository {
        FavoriteGroupRepository(modelContainer: modelContainer)
    }

    /// **Unter dem Nutzerdaten-Tor mit Lebensdauer-Prüfung** (B-731): Ein Stern für eine
    /// gelöschte Quelle bliebe für immer liegen. `unfavorite` bleibt ungetort — Wegräumen kann
    /// nichts verwaisen lassen.
    public func favorite(sourceID: UUID, kind: ChannelKind, groupTitle: String?) async throws {
        try await SourceWriteGate.withExclusiveAccess(sourceID: sourceID, on: .syncedUserData) {
            guard try existingMatches(
                sourceID: sourceID, kind: kind, groupTitle: groupTitle
            ).isEmpty else { return }
            try requireSourceExists(sourceID, in: modelContext)
            modelContext.insert(FavoriteGroup(sourceID: sourceID, kind: kind, groupTitle: groupTitle))
            try modelContext.saveUnlessResetting()
        }
    }

    public func unfavorite(sourceID: UUID, kind: ChannelKind, groupTitle: String?) throws {
        let matches = try existingMatches(sourceID: sourceID, kind: kind, groupTitle: groupTitle)
        guard !matches.isEmpty else { return }
        for match in matches { modelContext.delete(match) }
        try modelContext.saveUnlessResetting()
    }

    /// Favoriten-Menge über die übergebenen Quellen — Duplikate fallen im Set zusammen.
    public func favoriteKeys(sourceIDs: [UUID]) throws -> Set<FavoriteGroupKey> {
        guard !sourceIDs.isEmpty else { return [] }
        let visible = Set(sourceIDs)
        var descriptor = FetchDescriptor<FavoriteGroup>()
        descriptor.includePendingChanges = false
        let rows = try modelContext.fetch(descriptor)
        return Set(rows.compactMap { row in
            guard let sourceID = row.sourceID, visible.contains(sourceID) else { return nil }
            return FavoriteGroupKey(sourceID: sourceID, kind: row.kind, groupTitle: row.groupTitle)
        })
    }

    /// Test-Seam (Muster `HiddenGroupRepository.insertForTest`): legt eine ROHE Zweitzeile an,
    /// um CloudKit-Duplikate deterministisch zu simulieren — am Idempotenz-Guard vorbei.
    func insertForTest(sourceID: UUID, kind: ChannelKind, groupTitle: String?) throws {
        modelContext.insert(FavoriteGroup(sourceID: sourceID, kind: kind, groupTitle: groupTitle))
        try modelContext.saveUnlessResetting()
    }

    private func existingMatches(sourceID: UUID, kind: ChannelKind, groupTitle: String?) throws -> [FavoriteGroup] {
        let kindRaw = kind.rawValue
        let descriptor: FetchDescriptor<FavoriteGroup>
        if let groupTitle {
            descriptor = FetchDescriptor<FavoriteGroup>(
                predicate: #Predicate {
                    $0.sourceID == sourceID && $0.kindRawValue == kindRaw && $0.groupTitle == groupTitle
                }
            )
        } else {
            descriptor = FetchDescriptor<FavoriteGroup>(
                predicate: #Predicate {
                    $0.sourceID == sourceID && $0.kindRawValue == kindRaw && $0.groupTitle == nil
                }
            )
        }
        return try modelContext.fetch(descriptor)
    }
}
