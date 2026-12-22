import Foundation
import IPTVModels

/// Testbare UserDefaults-Persistenz für die geräte-lokale Entdecken-Auswahl. Der App-Target-
/// Wrapper hält nur die UI-nahe API; Datenformat, Scope und Revisionssemantik leben hier.
public enum DiscoverGroupSelectionPersistence {
    public static let revisionKey = "discoverGroupSelectionRevision"

    public static func stored(
        sourceID: UUID,
        kind: ChannelKind,
        defaults: UserDefaults = .standard
    ) -> DiscoverGroupSelectionState {
        let key = DiscoverGroupSelectionStorageKey(sourceID: sourceID, kind: kind).rawValue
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
        kind: ChannelKind,
        defaults: UserDefaults = .standard
    ) -> Bool {
        let updated = DiscoverGroupSelectionState.selected(groupTitle: groupTitle)
        guard stored(sourceID: sourceID, kind: kind, defaults: defaults) != updated,
            let data = try? JSONEncoder().encode(updated)
        else {
            return false
        }

        let key = DiscoverGroupSelectionStorageKey(sourceID: sourceID, kind: kind).rawValue
        guard ResetGate.refuse() == nil else { return false }
        defaults.set(data, forKey: key)
        defaults.set(defaults.integer(forKey: revisionKey) &+ 1, forKey: revisionKey)
        return true
    }
}
