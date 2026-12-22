import Foundation
import IPTVModels
import IPTVSync

/// Geräte-lokale Wahl der Entdecken-Gruppe. Die codierte Enum-Repräsentation trennt „noch nie
/// gewählt", den `nil`-Bucket und jeden realen Gruppentitel ohne kollidierendes Sentinel-String.
enum DiscoverGroupSelectionStore {
    static let revisionKey = DiscoverGroupSelectionPersistence.revisionKey

    static func stored(
        sourceID: UUID,
        kind: ChannelKind,
        _ defaults: UserDefaults = .standard
    ) -> DiscoverGroupSelectionState {
        DiscoverGroupSelectionPersistence.stored(
            sourceID: sourceID, kind: kind, defaults: defaults
        )
    }

    static func set(
        groupTitle: String?,
        sourceID: UUID,
        kind: ChannelKind,
        _ defaults: UserDefaults = .standard
    ) {
        DiscoverGroupSelectionPersistence.set(
            groupTitle: groupTitle, sourceID: sourceID, kind: kind, defaults: defaults
        )
    }

    // MARK: - Mehrere Kategorien (B-786)

    /// Die wirksame Kategorienliste. Solange nur der alte Einzelwert existiert, ist das genau er
    /// als Einer-Liste — deshalb verhält sich eine Quelle ohne neue Wahl exakt wie bisher.
    static func storedList(
        sourceID: UUID,
        kind: ChannelKind,
        _ defaults: UserDefaults = .standard
    ) -> DiscoverGroupSelectionListState {
        DiscoverGroupSelectionListPersistence.storedList(
            sourceID: sourceID, kind: kind, defaults: defaults
        )
    }

    /// Synchronisierte Auswahl einer Quellenzeile; nur solange das additive CloudKit-Feld noch
    /// fehlt, gilt die frühere gerätelokale Wahl als reiner Lesefallback.
    static func storedList(
        source: Source,
        kind: ChannelKind,
        _ defaults: UserDefaults = .standard
    ) -> DiscoverGroupSelectionListState {
        storedList(
            data: selectionData(source: source, kind: kind),
            sourceID: source.id,
            kind: kind,
            defaults
        )
    }

    static func storedList(
        source: SourceSnapshot,
        kind: ChannelKind,
        _ defaults: UserDefaults = .standard
    ) -> DiscoverGroupSelectionListState {
        let data: Data? = switch kind {
        case .vod: source.discoverVODSelectionData
        case .series: source.discoverSeriesSelectionData
        case .live: nil
        }
        return storedList(data: data, sourceID: source.id, kind: kind, defaults)
    }

    private static func storedList(
        data: Data?, sourceID: UUID, kind: ChannelKind, _ defaults: UserDefaults
    ) -> DiscoverGroupSelectionListState {
        if let data {
            return SyncedDiscoverGroupSelectionPayload.listState(from: data)
        }
        return storedList(sourceID: sourceID, kind: kind, defaults)
    }

    private static func selectionData(source: Source, kind: ChannelKind) -> Data? {
        switch kind {
        case .vod: source.discoverVODSelectionData
        case .series: source.discoverSeriesSelectionData
        case .live: nil
        }
    }
}

/// Geräte-lokale Wahl der Film-Kategorie für die Start-Bühne (B-512).
/// Unabhängig von „Filme entdecken"; solange unset, folgt die Bühne der Entdecken-Wahl.
enum HeroGroupSelectionStore {
    static let revisionKey = HeroGroupSelectionPersistence.revisionKey

    static func stored(
        sourceID: UUID,
        _ defaults: UserDefaults = .standard
    ) -> DiscoverGroupSelectionState {
        HeroGroupSelectionPersistence.stored(sourceID: sourceID, defaults: defaults)
    }

    static func set(
        groupTitle: String?,
        sourceID: UUID,
        _ defaults: UserDefaults = .standard
    ) {
        HeroGroupSelectionPersistence.set(
            groupTitle: groupTitle, sourceID: sourceID, defaults: defaults
        )
    }

    // MARK: - Fassade der Wahlen (B-979)

    /// Ob die Favoriten als Quelle der Bühne gewählt sind (gerätelokal je Quelle). Die Wahl bleibt auch dann
    /// gespeichert, wenn der letzte Favorit wegfällt (E10); ob sie wirkt, entscheidet `HeroStageSourceDecision`.
    static func favoritesChosen(sourceID: UUID, _ defaults: UserDefaults = .standard) -> Bool {
        HeroStageSelectionPersistence.favoritesChosen(sourceID: sourceID, defaults: defaults)
    }

    /// **Die drei Wege einer Wahl — und nur sie.** Jede schreibt Favoriten-Schalter **und** Kategorie und
    /// erhöht die Revision genau einmal, sobald sich einer der beiden Werte geändert hat.
    static func chooseFavorites(sourceID: UUID, _ defaults: UserDefaults = .standard) {
        HeroStageSelectionPersistence.apply(.favorites, sourceID: sourceID, defaults: defaults)
    }

    static func chooseCategory(_ groupTitle: String?, sourceID: UUID, _ defaults: UserDefaults = .standard) {
        HeroStageSelectionPersistence.apply(.category(groupTitle), sourceID: sourceID, defaults: defaults)
    }

    /// Zurück auf „Wie ‚Filme entdecken'" (Kategorie-Wert entfernen, Favoriten aus).
    static func chooseFollowDefault(sourceID: UUID, _ defaults: UserDefaults = .standard) {
        HeroStageSelectionPersistence.apply(.followDefault, sourceID: sourceID, defaults: defaults)
    }

    /// Persistiert nur, wenn bereits eine explizite (veraltete) Bühnen-Wahl existiert.
    static func repairStaleSelectionIfNeeded(
        groupTitle: String?,
        sourceID: UUID,
        shouldPersist: Bool,
        _ defaults: UserDefaults = .standard
    ) {
        let stored = stored(sourceID: sourceID, defaults)
        guard HeroGroupSelectionPersistence.shouldRepairStaleSelection(
            stored: stored, shouldPersist: shouldPersist
        ) else { return }
        set(groupTitle: groupTitle, sourceID: sourceID, defaults)
    }
}
