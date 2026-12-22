import SwiftUI
import SwiftData
import IPTVModels
import IPTVDesignSystem
import IPTVMetadata
import IPTVSync

/// Hero-Slideshow-Aufbau (B-497/B-503) — ausgelagert aus `HomeScreen+Discover.swift` (B-528,
/// T-007-Muster: file_length-Cap dort, reine Struktur-Aufteilung, keine Verhaltensänderung).
/// `HomeContent.HeroSlide` bleibt in `HomeScreen+Discover.swift` (dort auch von der
/// Entdecken-Sektion referenziert).
extension HomeContent {
    // MARK: - Hero-Slides (nur Filme, Szenenbild-Träger, je Sitzung aus den neuesten gezogen)

    /// Hero-Slides aus den NEUESTEN Titeln der Bühnen-Kategorie, gefiltert auf Titel mit
    /// Szenenbild (`rebuildRails`). Nur Filme (`.vod`) — siehe B-415/B-503.
    ///
    /// **B-706 kehrt eine Entwurfsentscheidung aus B-497 um:** Dort zog die Bühne bewusst ein
    /// zufälliges Fenster, damit sie sich nicht wiederholt. Am Gerät hat sich gezeigt, dass das
    /// bei großen Kategorien den gegenteiligen Eindruck macht — die Titel wirken beliebig, weil
    /// sie es aus Nutzersicht auch sind. Die Abwechslung kommt jetzt aus dem Ziehen aus einem Topf
    /// der neuesten Titel, nicht aus der Position im Katalog. `warmBackdrops: false` ist der
    /// schnelle Cache-Pfad, damit Rails nicht auf Netz warten.
    func makeHeroSlides(
        build stage: HeroStageBuild,
        sourceIDs: [UUID],
        store: RailArtworkStore?,
        warmBackdrops: Bool = false,
        posterStage: PosterStageBuild? = nil,
        lookupBudget: HeroLookupBudget? = nil
    ) async -> [HeroSlide] {
        let seed = stage.seed
        let reads = LockedCatalogReads(
            cache: ChannelCacheRepository.make(modelContainer: modelContext.container), epoch: stage.epoch
        )
        guard let sourceID = sourceIDs.first else { return [] }

        // B-979: Favoriten als Quelle der Bühne — vor der Kategorie-Auflösung und der Selbstheilung der
        // Kategorie-Wahl (die bleibt unberührt); ohne Favoriten-Folie (E5) weiter mit der Kategorie.
        let inputs = FavoriteStageInputs(seed: seed, store: store, warmBackdrops: warmBackdrops, posterStage: posterStage, lookupBudget: lookupBudget)
        if let slides = await makeFavoriteHeroSlidesIfEffective(sourceID: sourceID, locks: reads.locks, inputs: inputs) { return slides }
        // E11: Ohne Favoriten-Folie (kein Bild, E5) gilt die Kategorie-Regel — bei ausgeblendeten Filmen keine Bühne.
        guard !hiddenSections.contains(.heroStage) else { return [] }

        // B-876 PR 7b: Die Kategorien kommen mit dem Sperrstand; die Seiten lesen unten ihr Urteil in
        // der eigenen Klammer.
        let summaries = (try? await reads.cache.groups(sourceIDs: sourceIDs, kind: .vod, locks: reads.scope)) ?? []
        // B-512/B-801: eigene Bühnen-Kategorie bleibt lokal; ohne eigene Wahl folgt die Bühne
        // der ersten wirksamen, synchronisierten Entdecken-Filmgruppe. Solange das additive Feld
        // fehlt, bleibt die frühere lokale Wahl ein reiner Lesefallback.
        let legacy = DiscoverGroupSelectionStore.storedList(sourceID: sourceID, kind: .vod)
        let selectionRepository = DiscoverGroupSelectionRepository.make(
            modelContainer: modelContext.container
        )
        let discoverSelection = (try? await selectionRepository.storedList(
            sourceID: sourceID, kind: .vod, legacy: legacy
        )) ?? legacy
        let explicitHeroSelection = HeroGroupSelectionStore.stored(sourceID: sourceID)
        let effectiveHeroSelection: DiscoverGroupSelectionState
        if case .unset = explicitHeroSelection {
            effectiveHeroSelection = DiscoverGroupSelectionResolver.stageFollowSelection(
                available: summaries, storedList: discoverSelection
            )
        } else {
            effectiveHeroSelection = explicitHeroSelection
        }
        let resolution = DiscoverGroupSelectionResolver.resolve(
            available: summaries,
            stored: effectiveHeroSelection
        )
        guard let selected = resolution.selected else { return [] }
        guard !Task.isCancelled else { return [] }
        // Nie einen geerbten Fallback festschreiben — sonst folgt unset nicht mehr Entdecken.
        // B-876 PR 7b: Und nie einen **Sperr**-Rückfall: Fehlt die gespeicherte Kategorie nur, weil sie
        // gesperrt ist, bleibt die Wahl unberührt und gilt wieder, sobald entsperrt wird.
        HeroGroupSelectionStore.repairStaleSelectionIfNeeded(
            groupTitle: selected.groupTitle,
            sourceID: sourceID,
            shouldPersist: resolution.shouldPersist && !reads.epoch.snapshot.isEnforcing
        )

        // B-882: „Plakat pur" wählt die Titel nach Plakat und Plakatbreite, nicht nach Szenenbild.
        if let posterStage {
            return await makePosterHeroSlides(
                selected: selected, reads: reads, seed: seed, store: store, build: posterStage
            )
        }

        // Der Seed steckt jetzt allein in `buildHeroSlides` — das Sammeln ist deterministisch
        // (immer die neuesten), die Abwechslung entsteht erst beim Ziehen aus dem Topf.
        let candidates = await collectHeroBackdropCandidates(
            selected: selected,
            reads: reads,
            probe: HeroBackdropProbe(store: store, warmBackdrops: warmBackdrops, networkBudget: lookupBudget)
        )
        guard !Task.isCancelled, !candidates.isEmpty else { return [] }
        return await buildHeroSlides(
            from: candidates, seed: seed, store: store, groupTitle: selected.groupTitle
        )
    }
    /// Gebündelte Abhängigkeiten der Fenster-Probe — hält die Sammelfunktion kurz.
    struct HeroBackdropProbe {
        let store: RailArtworkStore?
        let warmBackdrops: Bool
        /// B-902 PR 4b (Plan 10.3): der Vorrat an Netz-Nachschlägen des ganzen Aufbaus
        /// (von `rebuildRails` je Aufbau angelegt) — Warm-up und Szenenbild-Laden teilen ihn. Ohne Vorrat (Tests,
        /// Plakat-Bühne) nur der gespeicherte Bestand.
        var networkBudget: HeroLookupBudget?
    }

    /// **Sammelt die neuesten Titel der Kategorie, bis der Topf voll ist** (B-706).
    ///
    /// **Die Sortierangabe ist der Kern dieser Änderung.** Bis B-706 lief dieser Aufruf ohne sie —
    /// und die Vorgabe des Lesewegs ist A–Z. Die Bühne zog also ein zufälliges Fenster aus der
    /// **alphabetischen** Liste; einen Datumsbezug gab es hier nie. Genau das war der Befund des
    /// Nutzers: Die Titel stammten sehr wohl aus der gewählten Kategorie, wirkten aber beliebig.
    ///
    /// `.discoverRail` ist dieselbe feste Klammer, die die Entdecken-Reihen seit B-646 benutzen —
    /// Anbieterdatum, dann Playlist-Position, dann Name. Bewusst dieselbe: Die Bühne ist wie die
    /// Reihen ein Schaufenster der Startseite und darf sich nicht ändern, weil im Filme-Tab anders
    /// sortiert wurde. Bei M3U-Quellen kommt die seit B-708 **gelernte** Wachstumsrichtung
    /// automatisch mit, denn der Leseweg löst sie selbst auf.
    ///
    /// Die Sammel-Logik selbst liegt im Paket (`HeroSlideSelection.collectNewest`), weil es für
    /// `Apple/Shared/` kein Testziel gibt. Hier bleiben nur die beiden Bausteine, die SwiftData
    /// und den Bildspeicher brauchen.
    private func collectHeroBackdropCandidates(
        selected: ChannelGroupSummary,
        reads: LockedCatalogReads,
        probe: HeroBackdropProbe
    ) async -> [CachedChannel] {
        // **Das Anwärmen zielt auf die volle Bühne, nicht auf den vollen Topf.** Es holt Bilder aus
        // dem Netz; den ganzen Topf zu wärmen vervielfachte die Zugriffe beim Kaltstart. Der
        // Preis: In der allerersten Sitzung mit kaltem Cache ist der Topf klein und die Rotation
        // entfaltet sich erst danach.
        //
        // **Das kleinere Ziel gehört an den Kollektor, nicht an die einzelne Seite.** Genau daran
        // ist die erste Fassung gescheitert: Sechs Treffer JE SEITE zu holen, während der
        // Kollektor auf vierundzwanzig wartete, überspringt die Ränge 6 bis 59 und sammelt
        // stattdessen 0–5, 60–65, 120–125 … — der Fehler, den B-706 gerade beseitigt, nur in klein.
        let ziel = probe.warmBackdrops
            ? HeroSlideSelection.slideLimit
            : HeroSlideSelection.poolTarget
        return await HeroSlideSelection.collectNewestPreferringPrimary(
            page: { offset, limit in
                await heroCandidatePage(selected: selected, reads: reads, offset: offset, limit: limit)
            },
            primaryKeep: { channels, needed, alreadyTaken in
                await filterHeroWindow(
                    channels: channels.filter { !alreadyTaken.contains(cardIdentity($0)) },
                    probe: probe, needed: needed, mode: .backdropOnly
                )
            },
            secondaryKeep: { channels, needed, alreadyTaken in
                await filterHeroWindow(
                    channels: channels.filter { !alreadyTaken.contains(cardIdentity($0)) },
                    probe: probe, needed: needed, mode: .providerOnly
                )
            },
            identity: { cardIdentity($0) },
            poolTarget: ziel
        )
    }

    /// Eine Seite der Bühnen-Kandidaten in „neueste zuerst"-Reihenfolge — für Szenenbild- und
    /// Plakat-Bühne dieselbe (B-882: aus `collectHeroBackdropCandidates` herausgezogen).
    func heroCandidatePage(
        selected: ChannelGroupSummary, reads: LockedCatalogReads, offset: Int, limit: Int
    ) async -> HeroSlideSelection.CandidatePage<CachedChannel> {
        // B-876 PR 7b: Das Urteil über die Kategorie fällt in der Klammer der Seite.
        let snapshots = (try? await reads.cache.channels(
            sourceID: selected.sourceID, kind: .vod, groupTitle: selected.groupTitle,
            limit: limit, offset: offset, sort: .discoverRail, locks: reads.locks
        )) ?? []
        // Das Katalogende meldet die DATENBANK, nicht die aufbereitete Liste darunter —
        // `materializeWindowChannels` darf Zeilen verwerfen.
        return HeroSlideSelection.CandidatePage(
            elements: materializeWindowChannels(
                snapshots: snapshots, sourceID: selected.sourceID, kind: .vod,
                preferredGroupTitle: selected.groupTitle, locks: reads.locks
            ),
            hasMore: snapshots.count == limit
        )
    }

    /// B-809: Backdrop-Pass und Anbieter-Auffüllung getrennt — sonst füllen Logos den Topf.
    /// B-882: `.posterOnly` für die Plakat-Bühne — nur Titel mit brauchbarem Plakat, kein Szenenbild.
    enum HeroImageMode {
        case backdropOnly
        case providerOnly
        case posterOnly
    }

    /// Cache-Pfad oder Warm-up bis `needed` Treffer — Rails/Poster nicht blockieren.
    func filterHeroWindow(
        channels: [CachedChannel],
        probe: HeroBackdropProbe,
        needed: Int,
        mode: HeroImageMode
    ) async -> [CachedChannel] {
        guard !channels.isEmpty, needed > 0 else { return [] }
        if mode == .posterOnly {
            return Array(channels.filter { stagePosterURL(for: $0, store: probe.store) != nil }.prefix(needed))
        }
        if probe.warmBackdrops {
            return await warmHeroWindow(channels: channels, probe: probe, needed: needed, mode: mode)
        }
        return await cachedHeroWindow(channels: channels, probe: probe, needed: needed, mode: mode)
    }

    /// B-809: Brauchbares Anbieterbild für die Bühne (tote URLs zählen nicht, B-753).
    func hasProviderHeroImage(_ channel: CachedChannel, store: RailArtworkStore?) -> Bool {
        guard let logo = DisplayArtworkPriority.usable(channel.logoURL) else { return false }
        return !(store?.isPosterUnavailable(logo) ?? false)
    }

    /// Kalter Cache / Warm-up: je nach Pass nur Backdrops oder nur Anbieterbilder.
    private func warmHeroWindow(
        channels: [CachedChannel],
        probe: HeroBackdropProbe,
        needed: Int,
        mode: HeroImageMode
    ) async -> [CachedChannel] {
        var matched: [CachedChannel] = []
        for channel in channels {
            guard !Task.isCancelled else { return [] }
            guard await warmWindowAccepts(channel, probe: probe, mode: mode) else { continue }
            matched.append(channel)
            if matched.count >= needed { break }
        }
        return Task.isCancelled ? [] : matched
    }

    /// Nimmt der Warm-up-Pfad diesen Kandidaten (lädt dafür ggf. das Szenenbild)? `.posterOnly`
    /// behandelt `filterHeroWindow` vorab.
    private func warmWindowAccepts(
        _ channel: CachedChannel, probe: HeroBackdropProbe, mode: HeroImageMode
    ) async -> Bool {
        switch mode {
        case .backdropOnly:
            return await hasBackdrop(channel, probe: probe)
        case .providerOnly:
            // Nur reine Anbieter-Kandidaten — Titel mit Backdrop gehören in den Primärpass.
            if await hasBackdrop(channel, probe: probe) { return false }
            return hasProviderHeroImage(channel, store: probe.store)
        case .posterOnly:
            return true
        }
    }

    /// Hat der Kandidat ein Szenenbild? Erst der Bestand (Speicher, dann Platte), ein Netz-Nachschlag nur,
    /// solange der Vorrat des Aufbaus reicht (Plan 10.3: Bühne 0–5 Anfragen).
    private func hasBackdrop(_ channel: CachedChannel, probe: HeroBackdropProbe) async -> Bool {
        guard let store = probe.store else { return false }
        return await loadHeroBackdropWithinBudget(channel, store: store, budget: probe.networkBudget)
    }

    /// Das Szenenbild eines Bühnen-Titels laden — erst der Bestand (Speicher, dann Platte, ohne Vorrat zu
    /// verbrauchen), ein Netz-Nachschlag nur aus dem Vorrat des Aufbaus. `true`, wenn danach eines vorliegt.
    /// Der eine Weg für Warm-up und `loadHeroBackdrops` (Plan 10.3: Bühne 0–5 Anfragen).
    func loadHeroBackdropWithinBudget(
        _ channel: CachedChannel, store: RailArtworkStore, budget: HeroLookupBudget?
    ) async -> Bool {
        guard let identity = store.backdropIdentity(for: channel) else { return false }
        return await store.loadBackdropWithinBudget(identity, budget: budget)
    }

    /// Nimmt der Cache-Pfad diesen Kandidaten? `.posterOnly` behandelt `filterHeroWindow` vorab.
    private func cachedWindowAccepts(
        _ channel: CachedChannel, hasBackdrop: Bool, probe: HeroBackdropProbe, mode: HeroImageMode
    ) -> Bool {
        switch mode {
        case .backdropOnly: hasBackdrop
        case .providerOnly: !hasBackdrop && hasProviderHeroImage(channel, store: probe.store)
        case .posterOnly: true
        }
    }

    /// Heißer Enrichment-Cache: Index-Lookups für Backdrops, Anbieterbilder ohne Netz.
    private func cachedHeroWindow(
        channels: [CachedChannel],
        probe: HeroBackdropProbe,
        needed: Int,
        mode: HeroImageMode
    ) async -> [CachedChannel] {
        // Kein Treffer im Enrichment-Cache ist kein Fehlerzustand für die Bühne — der
        // Sekundärpass kann Anbieterbilder trotzdem nutzen. Der Lader beantwortet das gebündelt
        // über die eine Leseregel (mit Kennung: die Zeile der Kennung).
        var withBackdrop: Set<EnrichmentIdentity> = []
        if let store = probe.store {
            let identities = channels.compactMap { store.backdropIdentity(for: $0) }
            // B-822 (E2): Auf die Bühne kommt jeder Titel mit TMDB-Szenenbild. Eine Wertung ist
            // keine Pflicht mehr — mit ihr fielen alle Serien (die Anbieter tragen keine) und die
            // M3U-Filme von der Bühne. Der Match-Nachweis steckt in der Tabelle selbst: Sie wird
            // nur über `TMDBLookup` gefüllt, das nur eindeutige Titel einträgt.
            withBackdrop = await store.identitiesWithBackdrop(identities)
        }
        guard !Task.isCancelled else { return [] }

        var matched: [CachedChannel] = []
        for channel in channels {
            let hasBackdrop = probe.store?.backdropIdentity(for: channel)
                .map { withBackdrop.contains($0) } ?? false
            guard cachedWindowAccepts(channel, hasBackdrop: hasBackdrop, probe: probe, mode: mode) else { continue }
            matched.append(channel)
            if matched.count >= needed { break }
        }
        return matched
    }

    /// Deterministische Ziehung und CatalogItems für die endgültigen Hero-Slides. `groupTitle`
    /// (B-533 ①): dieselbe B-512-Auflösung, die die Kandidaten geliefert hat — gilt für ALLE
    /// Slides dieses Baus (eine Bühnen-Kategorie pro Aufruf), reicht also unverändert durch.
    /// Die Kategorie-Bühne liefert nur Kanäle (Filme); die Favoriten-Bühne mischt Filme und Serien
    /// (`HeroContent`, B-979 PR 2).
    func buildHeroSlides(
        from candidates: [CachedChannel],
        seed: UInt64,
        store: RailArtworkStore?,
        groupTitle: String?,
        source: HeroStageSource = .category
    ) async -> [HeroSlide] {
        await buildHeroSlides(
            from: candidates.map { HeroContent.movie($0) }, seed: seed, store: store, groupTitle: groupTitle, source: source
        )
    }
}

// MARK: - Plakat-Bühne „Plakat pur" (B-882 PR 2)

/// Welcher Durchgang der Plakat-Bühne läuft.
enum PosterStageBuild {
    /// Durchgang 1: Breiten nur aus Merkliste und Platte, nie aus dem Netz.
    case firstPass
    /// Durchgang 2: Breiten zusätzlich per Netz (höchstens `PosterStageSizing.networkBudgetPerBuild`
    /// Prüfungen). `keeping` sind die bereits gezeigten Slides — sie bleiben, es kommen nur welche
    /// dazu.
    case networkPass(keeping: [HomeContent.HeroSlide])

    var allowsNetwork: Bool {
        if case .networkPass = self { true } else { false }
    }
}

extension HomeContent {
    /// Die gespeicherte oder vorgegebene Wahl dieser Fläche (B-898 R3b): „Automatisch“, „Plakat“ oder „Szenenbild“.
    /// Rohwert aus `@AppStorage`, Angebot und Vorgabe aus dem Kontext des Fensters (`AppRootView`).
    var artworkChoice: ArtworkPresentationChoice {
        ArtworkPresentation.choice(raw: artworkPresentationRaw, context: artworkContext)
    }

    /// Die aufgelöste Darstellung (B-882, B-898 R3b): dieselbe Auswertung wie auf den Detailseiten
    /// (`ArtworkPresentation.style(raw:context:)`). Unter „Automatisch“ folgt sie der Fensterform.
    var artworkStyle: ArtworkPresentationStyle {
        ArtworkPresentation.style(raw: artworkPresentationRaw, context: artworkContext)
    }

    /// **Der Aufbauplan der Bühne** (B-898 R3b): welche Titel, ob Szenenbilder geladen werden, ob die Folien die
    /// Beschreibung tragen. Er steht in der Aufbau-Kennung (`RailRebuildTaskID`) und hängt unter
    /// „Automatisch“ **nicht** an der Fensterform — Drehen baut die Reihen nicht neu auf. Alle
    /// Datenstellen lesen den Plan, nie den gezeichneten Aufbau (`stageArrangement`).
    var stageBuildPlan: HomeStageBuildPlan {
        #if os(tvOS)
        // Apple TV: nur die Wahl, nie das Fenster; Beschreibung in beiden Darstellungen (B-898 R4).
        HomeStageBuildPlan.tv(style: artworkStyle)
        #else
        HomeStageBuildPlan.resolve(
            raw: artworkPresentationRaw, context: artworkContext, windowWidth: stageWindowWidth
        )
        #endif
    }

    /// `true`, wenn die Bühne ihre Titel nach der Plakat-Regel wählt (400-px-Regel, kein Szenenbild geladen).
    var usesPosterStage: Bool { stageBuildPlan.usesPosterTitleRule }

    /// Der **gezeichnete** Aufbau der Bühne (B-898 R3b): nach aufgelöstem Stil, Fensterbreite und Fensterform,
    /// ohne Geräteabfrage (`HomeStageMetrics.arrangement`). Nur Zeichnen und Maße lesen ihn; die Datenarbeit
    /// liest `stageBuildPlan`.
    var stageArrangement: HomeStageMetrics.Arrangement {
        #if os(tvOS)
        // Apple TV: im Modus „Plakat“ zweigeteilt, sonst Szenenbild (wie bisher).
        PosterStageDecision.tvStageVariant(style: artworkStyle) == .programmheftSplit ? .split : .scene
        #else
        HomeStageMetrics.arrangement(
            style: artworkStyle, windowWidth: stageWindowWidth, windowShape: artworkContext.windowShape,
            isPlainPhone: artworkContext.isPlainPhone
        )
        #endif
    }

    /// Die Breite, mit der die Bühne rechnet: die gemessene, vor der ersten Messung die Breite eines
    /// Standardgeräts der Größenklasse (unverändert zu `heroStageMetrics`).
    var stageWindowWidth: CGFloat {
        viewportSize.width > 0 ? viewportSize.width : (horizontalSizeClass == .regular ? 820 : 393)
    }

    #if os(tvOS)
    /// **Maße der Start-Bühne — die eine Konstruktion für Zeichnen und Vorwärmen** (B-898 R4, Lehre aus
    /// #738). Breite und Höhe sind die des Bildschirms, `safeTop`/`safeBottom` die Sicherheitsränder,
    /// `contentLeading` die linke Randlinie. Der Aufbau folgt der Einstellung Plakat/Szenenbild.
    func tvStageMetrics(
        stageHeight: CGFloat, safeTop: CGFloat, safeBottom: CGFloat, contentLeading: CGFloat
    ) -> TVHomeStageMetrics {
        TVHomeStageMetrics(
            arrangement: usesPosterStage ? .poster : .scene,
            screen: CGSize(width: TVHomeStageMetrics.referenceWidth, height: stageHeight),
            safeTop: safeTop, safeBottom: safeBottom, contentLeading: contentLeading
        )
    }

    /// Maße der Bühne für das Zeichnen: aus dem gemessenen Layout-Kontext (`stageHeight(for:)` bleibt
    /// die Bühnenhöhe; sie hängt nie am Slide-Inhalt).
    func tvStageMetrics(for context: HomeContentLayoutContext) -> TVHomeStageMetrics {
        tvStageMetrics(
            stageHeight: Self.stageHeight(for: context),
            safeTop: context.topSafeInset,
            safeBottom: context.bottomInset - layoutMetrics.bottomClearance,
            contentLeading: context.railLeadingInset
        )
    }
    #endif

    /// Maße der Bühne aus dem gemessenen Fensterinhalt, dem oberen Sicherheitsrand und der Schriftgröße
    /// (`HomeStageMetrics`). **Die eine Konstruktion für Rendern und Vorwärmen**: Beide
    /// rufen sie mit den zusammengehörigen Eingaben **dieses Fensters** (Breite, Höhe, Ränder, Schrift);
    /// jedes Fenster wärmt nur mit seiner eigenen Geometrie vor. Vor der ersten Messung gilt die Breite
    /// eines Standardgeräts, ohne Höhenbegrenzung.
    func heroStageMetrics(topSafeInset: CGFloat) -> HomeStageMetrics {
        HomeStageMetrics(
            arrangement: stageArrangement,
            viewport: CGSize(width: stageWindowWidth, height: viewportSize.height),
            topInset: topSafeInset,
            bottomInset: bottomSafeInsetMeasured,
            horizontalInsets: (horizontalSafeInsetsMeasured.leading, horizontalSafeInsetsMeasured.trailing),
            dynamicTypeSize: dynamicTypeSize
        )
    }

    /// Braucht die Bühne Durchgang 2? Bei zu wenigen Folien (kalter Cache) — und in der
    /// Plakat-Bühne auch dann, wenn sie gelockert wurde: Die Netzprüfung füllt die Merkliste, damit
    /// der nächste reguläre Aufbau die scharfen Plakate nimmt. `limit` ist die Zahl, ab der die Bühne als voll
    /// gilt (B-979: bei Favoriten höchstens so viele wie Favoriten da sind).
    /// `relaxed` ist die Bildentscheidung der gerade gebauten Folien (`HeroSlide.posterStageRelaxed`).
    func needsColdHeroPass(heroSlideCount: Int, relaxed: Bool, limit: Int = HeroSlideSelection.slideLimit) -> Bool {
        heroSlideCount < limit || (usesPosterStage && relaxed)
    }

    /// Plakat-Adresse eines Kandidaten: gemerktes Katalogplakat, sonst brauchbares Anbieterbild —
    /// dieselbe Reihenfolge wie `CatalogItemMapping.catalogItem(for:)`.
    func stagePosterURL(for channel: CachedChannel, store: RailArtworkStore?) -> URL? {
        let provider = hasProviderHeroImage(channel, store: store) ? channel.logoURL : nil
        // B-902 PR 4b: Güte und Vorrang stecken schon in `posterURL(for:)` (TMDB vor Anbieter bei
        // vertrauenswürdiger Zuordnung, schwach nur ohne wirksames Anbieter-Cover) — kein Tor hier.
        return HeroStageFields.posterURL(for: channel, provider: provider, store: store)
    }

    /// Bühnen-Slides der Plakat-Bühne. Kandidaten: die neuesten Titel der Bühnen-Kategorie mit
    /// Plakat (Topf wie `HeroSlideSelection.poolTarget`). Dann Breiten (Durchgang 1 ohne Netz,
    /// Durchgang 2 mit gedeckeltem Netz) und `PosterStageDecision.selectStageTitles`.
    fileprivate func makePosterHeroSlides(
        selected: ChannelGroupSummary, reads: LockedCatalogReads, seed: UInt64,
        store: RailArtworkStore?, build: PosterStageBuild
    ) async -> [HeroSlide] {
        let probe = HeroBackdropProbe(store: store, warmBackdrops: false)
        let candidates = await HeroSlideSelection.collectNewest(
            page: { offset, limit in
                await heroCandidatePage(selected: selected, reads: reads, offset: offset, limit: limit)
            },
            keep: { channels, needed, taken in
                await filterHeroWindow(
                    channels: channels.filter { !taken.contains(cardIdentity($0)) },
                    probe: probe, needed: needed, mode: .posterOnly
                )
            },
            identity: { cardIdentity($0) }
        )
        guard !Task.isCancelled else { return [] }
        return await buildPosterHeroSlides(
            from: candidates, origin: HeroStageOrigin(groupTitle: selected.groupTitle, source: .category),
            seed: seed, store: store, build: build
        )
    }

    /// Der Rest der Plakat-Bühne ab den gesammelten Kandidaten — für Kategorie und Favoriten dieselbe Auswahl
    /// (Breiten, `PosterStageDecision`, Durchgang 2). **Durchgang 2 erweitert nur eine Bühne derselben Herkunft**
    /// (B-979): Stammt die gezeigte Bühne aus der anderen Quelle (Kategorie ↔ Favoriten), baut er nach
    /// der eigenen Bildentscheidung neu — nie eine gemischte Bühne, und die Lockerung der alten gilt nicht.
    func buildPosterHeroSlides(
        from candidates: [CachedChannel], origin: HeroStageOrigin,
        seed: UInt64, store: RailArtworkStore?, build: PosterStageBuild
    ) async -> [HeroSlide] {
        await buildPosterHeroSlides(
            from: candidates.map { HeroContent.movie($0) }, origin: origin, seed: seed, store: store, build: build
        )
    }

    /// Dieselbe Plakat-Bühne für Film, Xtream-Serie und M3U-Serie (B-979 PR 2, Favoriten).
    func buildPosterHeroSlides(
        from candidates: [HeroContent], origin: HeroStageOrigin,
        seed: UInt64, store: RailArtworkStore?, build: PosterStageBuild
    ) async -> [HeroSlide] {
        let (groupTitle, source) = (origin.groupTitle, origin.source)
        let sources = candidates.compactMap { content in
            stagePosterURL(for: content, store: store).map {
                PosterStageSizing.Source(id: heroIdentity(content), url: $0)
            }
        }
        let keeping: [HeroSlide]
        if case .networkPass(let shown) = build { keeping = shown } else { keeping = [] }
        let isSameOrigin = keeping.allSatisfy { $0.stageSource == source }
        let widths = await PosterStageSizing.widths(for: sources, allowNetwork: build.allowsNetwork) { url, network in
            await PosterImagePreheater.shared.sourcePixelSize(for: url, allowNetwork: network)
        }
        guard isBuildAlive else { return [] }
        let selection = PosterStageDecision.selectStageTitles(from: candidates.map {
            PosterStageDecision.StageCandidate(
                id: heroIdentity($0), sourcePixelWidth: widths[heroIdentity($0)]
            )
        })

        var chosen = Set(selection.ids)
        var kept: [HeroSlide] = []
        // Die Bildentscheidung der neu gebauten Folien: eigene Auswahl beim ersten Durchgang und beim Neuaufbau,
        // sonst die der gezeigten Bühne (die nur ungelockert erweitert wird).
        var relaxed = selection.isRelaxed
        if case .networkPass = build {
            // Durchgang 2: Gleiche Herkunft — gezeigte Slides bleiben, nur bestätigte Neuzugänge kommen dazu. Andere
            // Herkunft — Neuaufbau nach der eigenen Bildentscheidung.
            let plan = PosterStageDecision.networkPass(
                sameOrigin: isSameOrigin ? keeping.map(\.id) : nil,
                wasRelaxed: keeping.first?.posterStageRelaxed ?? false, refreshed: selection,
                limit: HeroSlideSelection.slideLimit, seed: seed
            )
            kept = plan.isRebuild ? [] : keeping
            chosen = Set(plan.additions)
            if !plan.isRebuild { relaxed = keeping.first?.posterStageRelaxed ?? false }
            guard !chosen.isEmpty else { return kept }
        }
        var built = await buildHeroSlides(
            from: candidates.filter { chosen.contains(heroIdentity($0)) },
            seed: seed, store: store, groupTitle: groupTitle, source: source
        )
        // Kein Zustand am Bildschirm: Die Entscheidung hängt an den Folien und gilt erst, wenn der Aufbau sie
        // veröffentlicht (`isRailBuildCurrent`). Ein gescheiterter oder überholter Aufbau hinterlässt nichts.
        for index in built.indices { built[index].posterStageRelaxed = relaxed }
        return kept + built
    }
}
