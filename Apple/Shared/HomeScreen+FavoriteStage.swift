import SwiftUI
import SwiftData
import IPTVModels
import IPTVDesignSystem
import IPTVSync

/// Woher die Folien einer Bühne stammen: Titel der Quelle (Kategoriename bzw. „Favoriten") und Art.
struct HeroStageOrigin {
    let groupTitle: String?
    let source: HeroStageSource
}

/// Die Eingaben des Favoriten-Bühnenbaus eines Durchgangs.
struct FavoriteStageInputs {
    let seed: UInt64
    let store: RailArtworkStore?
    let warmBackdrops: Bool
    let posterStage: PosterStageBuild?
    let lookupBudget: HeroLookupBudget?
}

/// Die Start-Bühne aus den Favoriten (B-979: Filme in PR 1, Serien in PR 2) — ausgelagert aus
/// `HomeScreen+HeroSlides.swift` (Dateilänge). Dieselben Bildfilter und Bauer wie die Kategorie-Bühne; hier
/// stehen nur die Kandidaten (sperrgerecht aufgelöst, gefaltet, nach sichtbaren Arten gefiltert, gemischt) und die
/// Verzweigung der beiden Durchgänge.
extension HomeContent {
    /// Die Film- und Serien-Favoriten der aktiven Quelle, sperrgerecht aufgelöst — **nur wenn die Favoriten-Wahl wirkt**
    /// (gewählt und mindestens ein Favorit, E2/E10); sonst `nil` und die Bühne folgt der Kategorie.
    ///
    /// Die Kandidaten kommen aus `favoriteEntries(locks:mode:)` (synchron auf dem Hauptakteur, Urteil in der
    /// Klammer der Zeilen) und **nicht** aus den gezeigten Favoriten-Reihen: Die sind leer, sobald der
    /// Nutzer die Reihe ausgeblendet hat. Gesperrte und verwaiste Favoriten fehlen schon im Join. Mit der Betriebsart
    /// der Titel-Listen (`TitleListMode.current`, wie beim Reihenbau) erscheinen mehrere Fassungen desselben Titels nur
    /// einmal. **E11:** Nur Arten, die der Nutzer sichtbar gelassen hat — Filme aus → nur Serien, Serien aus → nur Filme.
    func heroFavoriteStageCandidates(sourceID: UUID, locks: ContentLockSnapshot) -> [HeroContent]? {
        guard HeroGroupSelectionStore.favoritesChosen(sourceID: sourceID) else { return nil }
        let mode = TitleListMode.current
        let kinds = HeroStageSourceDecision.visibleKinds(visibleSections: ContentSectionVisibility.visible())
        let favorites: [HeroContent] = favoriteEntries(locks: locks, mode: mode.isGrouping ? mode : nil).compactMap { entry in
            let sourceKind = entry.sourceID.flatMap { sourcesByID[$0]?.kind }
            guard let content = HeroContent(entry, sourceKind: sourceKind), content.sourceID == sourceID,
                  kinds.contains(entry.kind) else { return nil }
            return content
        }
        guard HeroStageSourceDecision.effective(
            favoritesChosen: true, favoriteCount: favorites.count
        ) == .favorites else { return nil }
        return favorites
    }

    /// **Zeigt sich die Bühne?** Im Kategorie-Modus gilt die bestehende Regel (`hiddenSections`: Filme aus = keine Bühne).
    /// Nur wenn sie die Bühne ausblendet **wegen ausgeblendeter Filme** und die Favoriten-Wahl wirkt, entscheidet E11
    /// (`ContentSectionVisibility.showsFavoritesStage`): nicht ausgeblendet **und** Filme oder Serien sichtbar — dann
    /// gibt es Kandidaten der sichtbaren Arten. Die Favoriten-Berechnung läuft so nur, wenn sie das Ergebnis ändern kann.
    func showsHeroStage(sourceID: UUID?, locks: ContentLockSnapshot) -> Bool {
        if !hiddenSections.contains(.heroStage) { return true }
        guard let sourceID,
              ContentSectionVisibility.showsFavoritesStage(
                  homeHidden: HomeSectionVisibility.hidden(), visible: ContentSectionVisibility.visible()
              )
        else { return false }
        return heroFavoriteStageCandidates(sourceID: sourceID, locks: locks) != nil
    }

    /// Braucht die Bühne Durchgang 2? Mit wirksamen Favoriten gilt der Deckel `min(slideLimit, Favoriten)` —
    /// sonst baute jeder Aufbau mit wenigen Favoriten erneut einen Kalt-Durchgang. Fiel Durchgang 1 auf die
    /// Kategorie zurück, versucht Durchgang 2 die Favoriten mit dem Warm-up (Netz im Rahmen des Vorrats).
    func needsColdHeroPass(slides: [HeroSlide], sourceID: UUID?, locks: ContentLockSnapshot) -> Bool {
        guard let sourceID, let favorites = heroFavoriteStageCandidates(sourceID: sourceID, locks: locks) else {
            return needsColdHeroPass(heroSlideCount: slides.count, relaxed: slides.first?.posterStageRelaxed ?? false)
        }
        guard slides.first?.stageSource == .favorites else { return true }
        return needsColdHeroPass(
            heroSlideCount: slides.count, relaxed: slides.first?.posterStageRelaxed ?? false, limit: min(HeroSlideSelection.slideLimit, favorites.count)
        )
    }

    /// Die Favoriten-Bühne dieses Durchgangs — `nil`, wenn die Wahl nicht wirkt oder dieser Durchgang keine
    /// Favoriten-Folie liefert (kein Bild, E5): Dann fällt der Aufrufer auf die Kategorie zurück. Ein
    /// überholter Aufbau liefert `[]` und baut nichts weiter.
    func makeFavoriteHeroSlidesIfEffective(
        sourceID: UUID, locks: ContentLockSnapshot, inputs: FavoriteStageInputs
    ) async -> [HeroSlide]? {
        guard let favorites = heroFavoriteStageCandidates(sourceID: sourceID, locks: locks) else { return nil }
        let slides = await makeFavoriteHeroSlides(candidates: favorites, inputs)
        guard isBuildAlive else { return [] }
        return slides.isEmpty ? nil : slides
    }

    /// Bühnen-Folien aus den Favoriten (E3/E5/E8). Leer, wenn dieser Durchgang keine Favoriten-Folie liefert.
    private func makeFavoriteHeroSlides(candidates: [HeroContent], _ inputs: FavoriteStageInputs) async -> [HeroSlide] {
        let (seed, store) = (inputs.seed, inputs.store)
        let (warmBackdrops, posterStage, lookupBudget) = (inputs.warmBackdrops, inputs.posterStage, inputs.lookupBudget)
        // E3: **Vor** Bildfilter und Deckel mischen — sonst erschienen ab dem 25. Favoriten nie welche. Filme und Serien
        // liegen dabei in einem Topf (E4).
        let mixed = HeroSlideSelection.mixed(candidates, identity: { heroIdentity($0) }, seed: seed)
        let page: (Int, Int) async -> HeroSlideSelection.CandidatePage<HeroContent> = { offset, limit in
            let end = min(offset + limit, mixed.count)
            return HeroSlideSelection.CandidatePage(
                elements: offset < end ? Array(mixed[offset..<end]) : [], hasMore: end < mixed.count
            )
        }
        let groupTitle = String(localized: "Favoriten")

        if let posterStage {
            let probe = HeroBackdropProbe(store: store, warmBackdrops: false)
            let found = await HeroSlideSelection.collectNewest(
                page: page,
                keep: { contents, needed, taken in
                    await filterHeroContents(
                        contents.filter { !taken.contains(heroIdentity($0)) },
                        probe: probe, needed: needed, mode: .posterOnly
                    )
                },
                identity: { heroIdentity($0) }
            )
            guard !Task.isCancelled, !found.isEmpty else { return [] }
            return await buildPosterHeroSlides(
                from: found, origin: HeroStageOrigin(groupTitle: groupTitle, source: .favorites),
                seed: seed, store: store, build: posterStage
            )
        }

        let probe = HeroBackdropProbe(store: store, warmBackdrops: warmBackdrops, networkBudget: lookupBudget)
        // Wie bei der Kategorie: Das Warm-up zielt auf die volle Bühne, der Cache-Pfad auf den vollen Topf.
        let found = await HeroSlideSelection.collectNewestPreferringPrimary(
            page: page,
            primaryKeep: { contents, needed, taken in
                await filterHeroContents(
                    contents.filter { !taken.contains(heroIdentity($0)) },
                    probe: probe, needed: needed, mode: .backdropOnly
                )
            },
            secondaryKeep: { contents, needed, taken in
                await filterHeroContents(
                    contents.filter { !taken.contains(heroIdentity($0)) },
                    probe: probe, needed: needed, mode: .providerOnly
                )
            },
            identity: { heroIdentity($0) },
            poolTarget: warmBackdrops ? HeroSlideSelection.slideLimit : HeroSlideSelection.poolTarget
        )
        guard !Task.isCancelled, !found.isEmpty else { return [] }
        return await buildHeroSlides(
            from: found, seed: seed, store: store, groupTitle: groupTitle, source: .favorites
        )
    }
}
