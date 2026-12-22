import Foundation
import IPTVModels

/// Stabiler UserDefaults-Schlüssel für die Bühnen-Kategorie je aktiver Quelle.
/// Nur `.vod` — die Start-Bühne speist sich ausschließlich aus Filmen.
public struct HeroGroupSelectionStorageKey: Sendable, Equatable, Hashable {
    public let rawValue: String

    public init(sourceID: UUID) {
        rawValue = "heroGroupSelection.\(sourceID.uuidString.lowercased()).\(ChannelKind.vod.rawValue)"
    }
}

/// Testbare UserDefaults-Persistenz für die geräte-lokale Bühnen-Kategorie.
/// Getrennt von „Filme entdecken“, damit beide Oberflächen unabhängig wählbar bleiben (B-512).
public enum HeroGroupSelectionPersistence {
    public static let revisionKey = "heroGroupSelectionRevision"

    public static func stored(
        sourceID: UUID,
        defaults: UserDefaults = .standard
    ) -> DiscoverGroupSelectionState {
        let key = HeroGroupSelectionStorageKey(sourceID: sourceID).rawValue
        guard let data = defaults.data(forKey: key),
            let state = try? JSONDecoder().decode(DiscoverGroupSelectionState.self, from: data)
        else {
            return .unset
        }
        return state
    }

    @discardableResult
    public static func set(
        groupTitle: String?,
        sourceID: UUID,
        defaults: UserDefaults = .standard
    ) -> Bool {
        let updated = DiscoverGroupSelectionState.selected(groupTitle: groupTitle)
        guard stored(sourceID: sourceID, defaults: defaults) != updated,
            let data = try? JSONEncoder().encode(updated)
        else {
            return false
        }

        let key = HeroGroupSelectionStorageKey(sourceID: sourceID).rawValue
        guard ResetGate.refuse() == nil else { return false }
        defaults.set(data, forKey: key)
        defaults.set(defaults.integer(forKey: revisionKey) &+ 1, forKey: revisionKey)
        return true
    }

    /// Selbstheilung nur für bereits explizite Bühnen-Wahlen.
    /// Ein `.unset`-Zustand darf nicht durch einen Resolver-Fallback „festgeschrieben“ werden —
    /// sonst folgt die Bühne später nicht mehr der Entdecken-Filmgruppe.
    public static func shouldRepairStaleSelection(
        stored: DiscoverGroupSelectionState,
        shouldPersist: Bool
    ) -> Bool {
        guard shouldPersist else { return false }
        if case .selected = stored { return true }
        return false
    }
}
