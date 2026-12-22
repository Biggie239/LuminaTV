import Foundation
import SwiftData
import Synchronization
import IPTVModels
import IPTVSync

private struct LiveDiscoverSelectionContext: Sendable {
    let surface: DiscoverGroupSelectionSurface
    let repository: DiscoverGroupSelectionRepository
}

/// Die Herkunft der zuletzt gelesenen Gruppen: Wurde unter greifender Sperre gelesen, darf ein Rückfall
/// daraus nie festgeschrieben werden — auch dann nicht, wenn die Sperre bis dahin geöffnet wurde.
private final class GroupReadOrigin: Sendable {
    private let enforcing = Mutex(true)  // bis zur ersten Lesung: nicht zulässig
    func record(enforcing value: Bool) { enforcing.withLock { $0 = value } }
    var wasEnforcing: Bool { enforcing.withLock { $0 } }
}

/// Der Sperrstand der Auswahllisten (B-876 PR 7b): wird **bei jedem Abruf** gelesen, nicht beim Bau
/// des Laders — der Lader überlebt ein Wieder-Sperren. Läuft auf dem Hauptakteur, weil das Modell dort lebt.
typealias DiscoverLockScopeProvider = @MainActor @Sendable () -> ContentLockScope

extension ParentalControlModel {
    /// Für die Auswahllisten: der Sperrstand zum Zeitpunkt des Abrufs.
    var discoverLockScopeProvider: DiscoverLockScopeProvider { { [self] in lockScope } }

    /// Kennung der Lese-Epoche für Lade-Kennungen: ändert sich bei Wieder-Sperren, Entsperren (greifender
    /// Stand ↔ offen) und Import unter greifender Sperre — ohne PIN nie.
    var lockEpochToken: String {
        let epoch = lockEpoch
        return "\(epoch.snapshot.cacheFingerprint ?? "-")#\(epoch.catalog)"
    }
}

extension DiscoverGroupSelectionLoader {
    static func live(modelContainer: ModelContainer, lockScope: @escaping DiscoverLockScopeProvider) -> Self {
        live(modelContainer: modelContainer, surface: .discover, lockScope: lockScope)
    }

    /// `lockScope` hat keinen Vorgabewert: Die Auswahllisten filtern mit dem Sperrstand, und unter
    /// greifender Sperre wird **nichts persistiert** — ein Rückfall, weil die gespeicherte Kategorie
    /// gesperrt ist, darf die gespeicherte Wahl nie überschreiben.
    static func live(
        modelContainer: ModelContainer,
        surface: DiscoverGroupSelectionSurface,
        lockScope: @escaping DiscoverLockScopeProvider
    ) -> Self {
        let repository = ChannelCacheRepository.make(modelContainer: modelContainer)
        let discoverRepository = DiscoverGroupSelectionRepository.make(modelContainer: modelContainer)
        let selectionContext = LiveDiscoverSelectionContext(
            surface: surface,
            repository: discoverRepository
        )
        let origin = GroupReadOrigin()
        return DiscoverGroupSelectionLoader(
            fetchGroups: { sourceID, kind in
                // Der Sperrstand der Gruppenlesung wird **einmal** erfasst; `persistSelection` urteilt
                // über genau diese Lesung, nicht über den Stand zum Zeitpunkt des Schreibens.
                let scope = await lockScope()
                origin.record(enforcing: scope.snapshot.isEnforcing)
                return try await repository.groups(sourceIDs: [sourceID], kind: kind, locks: scope)
            },
            loadStoredSelection: { sourceID, kind, available in
                await storedSelection(
                    sourceID: sourceID, kind: kind, available: available,
                    context: selectionContext
                )
            },
            persistSelection: { groupTitle, sourceID, _ in
                guard surface == .heroStage else { return }
                // Ein Rückfall aus einer Lesung unter greifender Sperre ist ein Sperr-Rückfall und wird nie
                // festgeschrieben — auch nicht, wenn zwischenzeitlich entsperrt wurde.
                guard !origin.wasEnforcing else { return }
                HeroGroupSelectionStore.repairStaleSelectionIfNeeded(
                    groupTitle: groupTitle, sourceID: sourceID, shouldPersist: true
                )
            }
        )
    }

    private static func storedSelection(
        sourceID: UUID,
        kind: ChannelKind,
        available: [ChannelGroupSummary],
        context: LiveDiscoverSelectionContext
    ) async -> DiscoverGroupSelectionState {
        let legacyKind: ChannelKind = context.surface == .heroStage ? .vod : kind
        let legacy = DiscoverGroupSelectionStore.storedList(
            sourceID: sourceID, kind: legacyKind
        )
        let stored = (try? await context.repository.storedList(
            sourceID: sourceID, kind: legacyKind, legacy: legacy
        )) ?? legacy
        if context.surface == .heroStage {
            let hero = HeroGroupSelectionStore.stored(sourceID: sourceID)
            guard case .unset = hero else { return hero }
            return DiscoverGroupSelectionResolver.stageFollowSelection(
                available: available, storedList: stored
            )
        }
        guard case let .selected(groupTitles) = stored,
            let first = groupTitles.first
        else { return .unset }
        return .selected(groupTitle: first)
    }

}

extension DiscoverGroupSelectionListLoader {
    /// Mehrfachauswahl der Entdecken-Kategorien (B-786 PR 3). Nur `.discover` — die Start-Bühne
    /// bleibt eine Einzelwahl und nutzt weiterhin `DiscoverGroupSelectionLoader.live`.
    ///
    /// Der Lader holt ausschließlich Gruppen. Auswahl und Katalog-Fallback bleiben schreibfrei;
    /// geschrieben wird nur über einen bewussten Tipp im Repository.
    static func live(modelContainer: ModelContainer, lockScope: @escaping DiscoverLockScopeProvider) -> Self {
        let repository = ChannelCacheRepository.make(modelContainer: modelContainer)
        return DiscoverGroupSelectionListLoader(
            fetchGroups: { sourceID, kind in
                try await repository.groups(sourceIDs: [sourceID], kind: kind, locks: await lockScope())
            }
        )
    }
}
