import Foundation
import SwiftData
import IPTVModels

/// Filter-Schlüssel einer ausgeblendeten Kategorie — Set-Element für die zentrale
/// Gruppen-Filterung (`ChannelCacheRepository.groups`, `CatalogSearcher`).
public struct HiddenGroupKey: Sendable, Hashable, Codable {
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

/// Schreibseite der Kategorie-Ausblendung (B-426) — die UI liest via `@Query`
/// (Einblende-Liste) bzw. über `hiddenKeys` (Filter-Menge). CloudKit kann auf dem synced Modell
/// Duplikate erzeugen (Regel 5, kein `.unique`) — `hide` ist deshalb idempotent (kein zweiter
/// Insert bei vorhandenem Treffer), `unhide` löscht ALLE Treffer (Duplikat-Räumung), exakt das
/// `FavoriteRepository`-Muster.
@ModelActor
public actor HiddenGroupRepository {
    /// Öffentlicher Konstruktor (Muster `FavoriteRepository.make` — Sichtbarkeit des
    /// synthetisierten Inits variiert zwischen Toolchain-Ständen).
    public static func make(modelContainer: ModelContainer) -> HiddenGroupRepository {
        HiddenGroupRepository(modelContainer: modelContainer)
    }

    /// **Unter dem Nutzerdaten-Tor mit Lebensdauer-Prüfung** (B-731, dieselbe Zusage wie bei den
    /// Favoriten): Eine Ausblende-Regel für eine gelöschte Quelle bliebe für immer liegen.
    /// `unhide` bleibt ungetort — Wegräumen kann nichts verwaisen lassen.
    public func hide(sourceID: UUID, kind: ChannelKind, groupTitle: String?) async throws {
        try await SourceWriteGate.withExclusiveAccess(sourceID: sourceID, on: .syncedUserData) {
            guard try existingMatches(
                sourceID: sourceID, kind: kind, groupTitle: groupTitle
            ).isEmpty else { return }
            try requireSourceExists(sourceID, in: modelContext)
            modelContext.insert(HiddenGroup(sourceID: sourceID, kind: kind, groupTitle: groupTitle))
            try modelContext.saveUnlessResetting()
        }
    }

    public func unhide(sourceID: UUID, kind: ChannelKind, groupTitle: String?) throws {
        let matches = try existingMatches(sourceID: sourceID, kind: kind, groupTitle: groupTitle)
        guard !matches.isEmpty else { return }
        for match in matches { modelContext.delete(match) }
        try modelContext.saveUnlessResetting()
    }

    /// Filter-Menge über die sichtbaren Quellen — Duplikate fallen im Set zusammen.
    public func hiddenKeys(sourceIDs: [UUID]) throws -> Set<HiddenGroupKey> {
        guard !sourceIDs.isEmpty else { return [] }
        let visible = Set(sourceIDs)
        var descriptor = FetchDescriptor<HiddenGroup>()
        descriptor.includePendingChanges = false
        let rows = try modelContext.fetch(descriptor)
        return Set(rows.compactMap { row in
            guard let sourceID = row.sourceID, visible.contains(sourceID) else { return nil }
            return HiddenGroupKey(sourceID: sourceID, kind: row.kind, groupTitle: row.groupTitle)
        })
    }

    /// Test-Seam (Muster `FavoriteRepository.insertForTest`): legt eine ROHE Zweitzeile an,
    /// um CloudKit-Duplikate deterministisch zu simulieren — am `hide`-Idempotenz-Guard vorbei.
    func insertForTest(sourceID: UUID, kind: ChannelKind, groupTitle: String?) throws {
        modelContext.insert(HiddenGroup(sourceID: sourceID, kind: kind, groupTitle: groupTitle))
        try modelContext.saveUnlessResetting()
    }

    private func existingMatches(sourceID: UUID, kind: ChannelKind, groupTitle: String?) throws -> [HiddenGroup] {
        let kindRaw = kind.rawValue
        let descriptor: FetchDescriptor<HiddenGroup>
        if let groupTitle {
            descriptor = FetchDescriptor<HiddenGroup>(
                predicate: #Predicate {
                    $0.sourceID == sourceID && $0.kindRawValue == kindRaw && $0.groupTitle == groupTitle
                }
            )
        } else {
            descriptor = FetchDescriptor<HiddenGroup>(
                predicate: #Predicate {
                    $0.sourceID == sourceID && $0.kindRawValue == kindRaw && $0.groupTitle == nil
                }
            )
        }
        return try modelContext.fetch(descriptor)
    }
}
