import Foundation
import SwiftData

/// Lokaler Abschlussmarker für die einmalige Besitz-Nachpflege von Cache-Zeilen aus der Zeit vor
/// `CachedSourceMeta` (B-634). Der Marker liegt bewusst im selben lokalen Store wie die Cache-
/// Daten: Ein Gerätewechsel oder ein wiederhergestellter Store startet die sichere Nachpflege neu.
@Model
public final class CacheOwnershipMigrationState {
    public var legacyOwnershipBackfillCompletedAt: Date?

    public init(legacyOwnershipBackfillCompletedAt: Date? = nil) {
        self.legacyOwnershipBackfillCompletedAt = legacyOwnershipBackfillCompletedAt
    }
}
