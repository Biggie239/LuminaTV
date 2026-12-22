import SwiftUI
import SwiftData
import IPTVModels
import IPTVSync

// B-782 PR 3 — Der Bauer des Plakat-Kopfes, abgetrennt von `CatalogGridScreen.swift`.
//
// **Warum eine eigene Datei:** Dieselbe Naht wie bei `+Load`, `+LanguageFilter` und `+TVLayout` —
// die Hauptdatei beantwortet „welche Kategorien zeigt dieser Tab", hier steht, was darüber liegt.
// Beide Plattformen bauen den Kopf aus DIESER einen Stelle; der Unterschied liegt allein darin, wo
// er eingehängt wird (Listenzeile auf iOS, Scroll-Stapel auf tvOS).

extension CatalogGroupContent {
    /// **Der Kopf über den Kategorien** (B-782 PR 3) — `nil`, solange es keine aktive Quelle gibt
    /// oder die Art keinen Kopf kennt. Beide Plattformen bauen ihn aus DIESER einen Stelle; der
    /// Unterschied liegt nur darin, wo er eingehängt wird (Listenzeile bzw. Scroll-Stapel).
    func heroHeader(onMoveDown: (() -> Void)? = nil) -> CatalogHeroHeader? {
        guard let activeSourceID, kind == .vod || kind == .series else { return nil }
        // B-876: „Alles gesperrt": kein Kopf. Greift die Sperre, fällt das Urteil im Scan des Kopfes
        // selbst (`CatalogHeroStore`, Konsistenz-Klammer); die Lese-Epoche entwertet seine Plätze.
        if case .lockEverything = parentalControl.lockSnapshot { return nil }
        #if os(tvOS)
        let stageFocused: FocusState<Bool>.Binding? = $tvHeroStageFocused
        let isStageHidden = !tvHeroTransition.isStageVisible
        #else
        let stageFocused: FocusState<Bool>.Binding? = nil
        let isStageHidden = false
        #endif
        return CatalogHeroHeader(
            kind: kind,
            sourceID: activeSourceID,
            source: sources.first(where: { $0.id == activeSourceID })
                .map(SourceSnapshot.init(copying:)),
            hiddenGroupKeys: heroHiddenGroupKeys,
            startGroupTitles: heroStartGroupTitles(sourceID: activeSourceID),
            onMoveDown: onMoveDown,
            stageFocused: stageFocused,
            isStageHidden: isStageHidden,
            lockEpoch: parentalControl.lockEpoch
        )
    }

    /// Nur die Ausblendungen dieser Quelle und Art. Die Sperr-Kategorien kommen nicht von hier (B-876).
    private var heroHiddenGroupKeys: Set<HiddenGroupKey> {
        var keys: Set<HiddenGroupKey> = []
        for row in hiddenGroups {
            guard let sourceID = row.sourceID else { continue }
            keys.insert(HiddenGroupKey(
                sourceID: sourceID, kind: row.kind,
                groupTitle: row.groupTitle.flatMap { $0.isEmpty ? nil : $0 }
            ))
        }
        return keys
    }

    /// Entdecken-Kategorien dieser Art, bei Filmen zusätzlich die Start-Bühne.
    ///
    /// Dieselbe Auflösung wie die Startseite: eine noch nie gewählte Liste fällt auf die größte
    /// Gruppe, eine bewusst leere bleibt leer. Die Sprachpille filtert hier nicht mit — sonst
    /// verlöre „DE“ die Start-Kategorie, sobald die Pille auf „EN“ steht.
    private func heroStartGroupTitles(sourceID: UUID) -> [String?] {
        _ = discoverSelectionRevision
        _ = heroSelectionRevision
        let available = groups
            .filter { $0.sourceID == sourceID }
            .map {
                ChannelGroupSummary(
                    sourceID: $0.sourceID, groupTitle: $0.groupTitle, channelCount: $0.channelCount,
                    adultChannelCount: $0.adultChannelCount
                )
            }
        let stored: DiscoverGroupSelectionListState
        if let source = sources.first(where: { $0.id == sourceID }) {
            stored = DiscoverGroupSelectionStore.storedList(source: source, kind: kind)
        } else {
            stored = DiscoverGroupSelectionStore.storedList(sourceID: sourceID, kind: kind)
        }
        var titles = DiscoverGroupSelectionResolver.resolveList(
            available: available, stored: stored
        ).map(\.groupTitle)
        guard kind == .vod else { return titles }
        let explicit = HeroGroupSelectionStore.stored(sourceID: sourceID)
        let effective: DiscoverGroupSelectionState
        if case .unset = explicit {
            effective = DiscoverGroupSelectionResolver.stageFollowSelection(
                available: available, storedList: stored
            )
        } else {
            effective = explicit
        }
        guard let stage = DiscoverGroupSelectionResolver.resolve(
            available: available, stored: effective
        ).selected?.groupTitle else { return titles }
        let foldedStage = stage.isEmpty ? nil : stage
        let already = titles.contains { title in
            let folded = (title?.isEmpty == false) ? title : nil
            return folded == foldedStage
        }
        if !already { titles.append(stage) }
        return titles
    }
}
