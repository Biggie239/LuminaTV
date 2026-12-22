import Foundation
import OSLog
import IPTVModels

public enum DiscoverGroupSelectionLoadState: Sendable, Equatable {
    case idle
    case loading
    case content(groups: [ChannelGroupSummary], selected: ChannelGroupSummary)
    case empty
    case failed
}

/// Gemeinsamer Ladepfad für Home-Gruppenauswahl und Einstellungen. Ein fehlgeschlagener Fetch
/// wird bewusst vor dem Lesen oder Reparieren der gespeicherten Auswahl beendet: Netzwerk-/Cache-
/// Fehler dürfen niemals wie eine leere Quelle wirken oder einen gültigen lokalen Wert ersetzen.
public struct DiscoverGroupSelectionLoader: Sendable {
    public typealias FetchGroups = @Sendable (UUID, ChannelKind) async throws -> [ChannelGroupSummary]
    /// Bekommt die bereits geholten Gruppen mit (B-786): Der Bühnen-Follow muss der ersten
    /// Kategorie folgen, die es **noch gibt** — dafür braucht er den Verzeichnisstand, und ein
    /// zweiter Read wäre sowohl teuer als auch eine zweite, abweichende Wahrheit.
    public typealias LoadStoredSelection =
        @Sendable (UUID, ChannelKind, [ChannelGroupSummary]) async -> DiscoverGroupSelectionState
    public typealias PersistSelection = @Sendable (String?, UUID, ChannelKind) async -> Void

    private static let logger = Log.discoverGroupSelection

    private let fetchGroups: FetchGroups
    private let loadStoredSelection: LoadStoredSelection
    private let persistSelection: PersistSelection

    public init(
        fetchGroups: @escaping FetchGroups,
        loadStoredSelection: @escaping LoadStoredSelection,
        persistSelection: @escaping PersistSelection
    ) {
        self.fetchGroups = fetchGroups
        self.loadStoredSelection = loadStoredSelection
        self.persistSelection = persistSelection
    }

    public func load(sourceID: UUID, kind: ChannelKind) async -> DiscoverGroupSelectionLoadState {
        do {
            let groups = try await fetchGroups(sourceID, kind)
            guard !groups.isEmpty else { return .empty }

            let stored = await loadStoredSelection(sourceID, kind, groups)
            let resolution = DiscoverGroupSelectionResolver.resolve(
                available: groups,
                stored: stored
            )
            guard let selected = resolution.selected else { return .empty }

            if resolution.shouldPersist {
                await persistSelection(selected.groupTitle, sourceID, kind)
            }
            return .content(groups: groups, selected: selected)
        } catch {
            let errorType = String(reflecting: type(of: error))
            Self.logger.error("Gruppen konnten nicht geladen werden: \(errorType, privacy: .public)")
            return .failed
        }
    }
}
