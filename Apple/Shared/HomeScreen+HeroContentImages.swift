import SwiftUI
import IPTVDesignSystem
import IPTVMetadata
import IPTVModels
import IPTVSync

/// **Bilder der Bühnen-Inhalte jeder Art** (B-979 PR 2): Szenenbild, Plakat und Anbieterbild für Film, Xtream-Serie und
/// M3U-Serie — ausschließlich aus dem gespeicherten Bestand und dem Netz-Vorrat des Aufbaus (`HeroLookupBudget`), kein
/// neuer Netzweg. Kanäle gehen durch dieselben Regeln wie bisher (`loadHeroBackdropWithinBudget`, `stagePosterURL`);
/// die M3U-Serie hat keine Kanalzeile und wird über ihren Verzeichnistitel (`.tv`) zugeordnet.
extension HomeContent {
    // MARK: - Szenenbild

    /// Das geladene Szenenbild des Inhalts (nur Speicher, kein Netz).
    func heroBackdropURL(for content: HeroContent, store: RailArtworkStore) -> String? {
        switch content {
        case .movie(let channel), .xtreamSeries(let channel):
            store.backdropURL(for: channel)
        case .m3uSeries(let series):
            store.backdropIdentity(seriesTitle: series.displayTitle).flatMap { store.backdropURL(forKey: $0.displayKey) }
        }
    }

    /// Das Szenenbild laden — erst der Bestand, ein Netz-Nachschlag nur aus dem Vorrat des Aufbaus
    /// (`loadHeroBackdropWithinBudget`); `true`, wenn danach eines vorliegt.
    func loadHeroBackdropWithinBudget(
        _ content: HeroContent, store: RailArtworkStore, budget: HeroLookupBudget?
    ) async -> Bool {
        switch content {
        case .movie(let channel), .xtreamSeries(let channel):
            return await loadHeroBackdropWithinBudget(channel, store: store, budget: budget)
        case .m3uSeries(let series):
            guard let identity = store.backdropIdentity(seriesTitle: series.displayTitle) else { return false }
            return await store.loadBackdropWithinBudget(identity, budget: budget)
        }
    }

    // MARK: - Plakat und Anbieterbild

    /// Brauchbares Anbieterbild (tote Adressen zählen nicht, B-753). Bei der M3U-Serie das Verzeichnisbild — wie auf
    /// ihrer Karte erlaubt (B-809), auch wenn es oft ein Folgenbild der ersten Episode ist.
    func hasProviderHeroImage(_ content: HeroContent, store: RailArtworkStore?) -> Bool {
        switch content {
        case .movie(let channel), .xtreamSeries(let channel):
            return hasProviderHeroImage(channel, store: store)
        case .m3uSeries(let series):
            guard let logo = DisplayArtworkPriority.usable(series.logoURL) else { return false }
            return !(store?.isPosterUnavailable(logo) ?? false)
        }
    }

    /// Plakat-Adresse des Inhalts für die Plakat-Bühne: bei Kanälen wie bisher, bei der M3U-Serie das TMDB-Seriencover,
    /// sonst das brauchbare Verzeichnisbild (dieselbe Reihenfolge wie `CatalogItemMapping.catalogItem(series:)`).
    func stagePosterURL(for content: HeroContent, store: RailArtworkStore?) -> URL? {
        switch content {
        case .movie(let channel), .xtreamSeries(let channel):
            return stagePosterURL(for: channel, store: store)
        case .m3uSeries(let series):
            let provider = hasProviderHeroImage(content, store: store) ? series.logoURL : nil
            return DisplayArtworkPriority.seriesCardPoster(
                tmdbPoster: store?.posterURL(seriesTitle: series.displayTitle), providerLogo: provider
            ).flatMap { URL(string: $0) }
        }
    }

    // MARK: - Schlüssel für den Nachlauf der Plakate

    /// Die Anzeige-Schlüssel, unter denen ein eintreffendes Szenenbild oder Plakat diese Folie findet.
    func heroDisplayKeys(for content: HeroContent, store: RailArtworkStore) -> [EnrichmentDisplayKey] {
        switch content {
        case .movie(let channel), .xtreamSeries(let channel):
            return [store.backdropDisplayKey(for: channel), store.displayKey(for: channel)].compactMap { $0 }
        case .m3uSeries(let series):
            return [
                store.backdropIdentity(seriesTitle: series.displayTitle)?.displayKey,
                store.displayKey(seriesTitle: series.displayTitle)
            ].compactMap { $0 }
        }
    }

    /// Das Anbieter-Cover, das ein Plakat aus **schwacher** Zuordnung nicht verdrängt (Plan 5.2). Das Verzeichnisbild einer
    /// M3U-Serie zählt dabei nicht (Platzhalter, `RailArtworkStore.posterURL(seriesTitle:)`).
    func heroProviderPoster(for content: HeroContent, store: RailArtworkStore) -> String? {
        switch content {
        case .movie(let channel), .xtreamSeries(let channel): store.effectiveProviderPosterURL(for: channel)
        case .m3uSeries: nil
        }
    }

    /// Die Anbieterbilder einer Folie: das wirksame Cover und das, was sonst nur als letzter Ersatz dient.
    struct ProviderStagePoster {
        var cover: String?
        var fallback: String?
    }

    func providerStagePoster(for content: HeroContent, store: RailArtworkStore) -> ProviderStagePoster {
        let directoryImage: String? = if case .m3uSeries(let series) = content {
            DisplayArtworkPriority.usable(series.logoURL).flatMap { store.isPosterUnavailable($0) ? nil : $0 }
        } else { nil }
        return ProviderStagePoster(cover: heroProviderPoster(for: content, store: store), fallback: directoryImage)
    }

    /// Was die in dieser Sitzung besuchte Detailseite zeigt (B-975), sonst `nil`.
    func visitedDetail(for content: HeroContent, store: RailArtworkStore) -> VisitedDetailTitle? {
        switch content {
        case .movie(let channel), .xtreamSeries(let channel): store.visitedDetail(for: CatalogEntryKey(channel: channel))
        case .m3uSeries(let series): store.visitedDetail(for: CatalogEntryKey(series: series))
        }
    }

    // MARK: - Bildfilter für gemischte Kandidaten

    /// **Der Bildfilter der Favoriten-Bühne** — dieselben drei Modi wie `filterHeroWindow`, aber für Film, Xtream-Serie
    /// und M3U-Serie gemeinsam und in Reihenfolge der (gemischten) Kandidaten, bis `needed` Treffer da sind.
    func filterHeroContents(
        _ contents: [HeroContent], probe: HeroBackdropProbe, needed: Int, mode: HeroImageMode
    ) async -> [HeroContent] {
        guard !contents.isEmpty, needed > 0 else { return [] }
        if mode == .posterOnly {
            return Array(contents.filter { stagePosterURL(for: $0, store: probe.store) != nil }.prefix(needed))
        }
        var withBackdrop: Set<EnrichmentIdentity> = []
        if !probe.warmBackdrops, let store = probe.store {
            // Kalter Cache und Warm-up unterscheiden sich nur im Nachschlagen; der Cache-Pfad fragt gebündelt.
            withBackdrop = await store.identitiesWithBackdrop(contents.compactMap { backdropIdentity(of: $0, store: store) })
        }
        guard !Task.isCancelled else { return [] }
        var matched: [HeroContent] = []
        for content in contents {
            guard !Task.isCancelled else { return [] }
            let hasBackdrop = probe.warmBackdrops
                ? await warmHasBackdrop(content, probe: probe)
                : probe.store.flatMap { backdropIdentity(of: content, store: $0) }.map { withBackdrop.contains($0) } ?? false
            guard accepts(content, hasBackdrop: hasBackdrop, probe: probe, mode: mode) else { continue }
            matched.append(content)
            if matched.count >= needed { break }
        }
        return matched
    }

    /// Nimmt der Bildfilter diesen Inhalt? Wie `cachedWindowAccepts` für Kanäle: Szenenbild-Durchgang nur mit Szenenbild,
    /// Anbieter-Durchgang nur ohne Szenenbild, aber mit brauchbarem Anbieterbild.
    private func accepts(_ content: HeroContent, hasBackdrop: Bool, probe: HeroBackdropProbe, mode: HeroImageMode) -> Bool {
        switch mode {
        case .backdropOnly: hasBackdrop
        case .providerOnly: !hasBackdrop && hasProviderHeroImage(content, store: probe.store)
        case .posterOnly: true
        }
    }

    private func backdropIdentity(of content: HeroContent, store: RailArtworkStore) -> EnrichmentIdentity? {
        switch content {
        case .movie(let channel), .xtreamSeries(let channel): store.backdropIdentity(for: channel)
        case .m3uSeries(let series): store.backdropIdentity(seriesTitle: series.displayTitle)
        }
    }

    private func warmHasBackdrop(_ content: HeroContent, probe: HeroBackdropProbe) async -> Bool {
        guard let store = probe.store else { return false }
        return await loadHeroBackdropWithinBudget(content, store: store, budget: probe.networkBudget)
    }
}
