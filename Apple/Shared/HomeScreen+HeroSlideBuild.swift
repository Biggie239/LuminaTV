import SwiftUI
import SwiftData
import IPTVModels
import IPTVDesignSystem
import IPTVMetadata
import IPTVSync

/// **Der Folienbau für Film, Xtream-Serie und M3U-Serie** (B-979 PR 2) — ausgelagert aus `HomeScreen+HeroSlides.swift`
/// (Dateilänge). Die Kategorie-Bühne liefert nur Filme; die Favoriten-Bühne mischt alle drei Fälle.
extension HomeContent {
    func buildHeroSlides(
        from candidates: [HeroContent],
        seed: UInt64,
        store: RailArtworkStore?,
        groupTitle: String?,
        source: HeroStageSource = .category
    ) async -> [HeroSlide] {
        let pickedIDs = HeroSlideSelection.pick(
            candidates: candidates.map(heroIdentity),
            seed: seed,
            limit: HeroSlideSelection.slideLimit
        )
        let contentByID = Dictionary(
            candidates.map { (heroIdentity($0), $0) }, uniquingKeysWith: { first, _ in first }
        )

        // B-889: Gespeicherte Anbieter-Querbilder (Xtream-Filme) kommen rein lokal aus dem Cache.
        let xtreamSourceIDs = Set(sources.filter { $0.kind == .xtream }.map(\.id))
        let providerDetails = ProviderDetailCache.make(modelContainer: modelContext.container)
        var slides: [HeroSlide] = []
        for id in pickedIDs {
            guard !Task.isCancelled, let content = contentByID[id] else { continue }
            var slide = await heroSlide(
                id: id, content: content, store: store, groupTitle: groupTitle,
                known: (xtreamSourceIDs, providerDetails)
            )
            slide.stageSource = source
            slides.append(slide)
        }
        return slides
    }

    /// Eine Folie aus einem Inhalt — Film und Xtream-Serie über ihre Kanalzeile, M3U-Serie über das Verzeichnis. Das
    /// gespeicherte Anbieter-Querbild gibt es nur beim Film (`heroProviderBackdrop`); Serien kennen keines.
    private func heroSlide(
        id: String, content: HeroContent, store: RailArtworkStore?, groupTitle: String?,
        known context: (xtreamSourceIDs: Set<UUID>, cache: ProviderDetailCache)
    ) async -> HeroSlide {
        // B-902 PR 4b: Texte, Wertung und Szenenbild aus der gespeicherten TMDB-Zeile, ohne Schalter
        // und nach Güte der Zuordnung (`HeroStageFields`). Die Auswahl der Kandidaten hat
        // `cachedHeroWindow` schon getroffen. Die Beschreibung trägt nur der Apple TV (B-974).
        var known: (alive: String?, known: String?) = (nil, nil)
        var storedDetails: ProviderDetailEntry?
        if let channel = content.movieChannel, let sourceID = channel.sourceID, context.xtreamSourceIDs.contains(sourceID) {
            storedDetails = try? await context.cache.entry(sourceID: sourceID, streamID: channel.streamID)
            known = heroProviderBackdrop(storedDetails?.metadata.providerBackdropURL)
        }
        var provider: HeroProviderValues
        switch content {
        case .movie(let channel), .xtreamSeries(let channel):
            provider = HeroProviderValues(channel: channel, plan: stageBuildPlan, backdropURL: known.alive)
        case .m3uSeries:
            provider = HeroProviderValues()
        }
        if let storedDetails {
            provider.adopt(stored: storedDetails)
        } else if case .xtreamSeries(let channel) = content {
            provider = await HeroProviderValues.storedIdentity(
                kind: .series, sourceID: channel.sourceID, streamID: channel.streamID, container: modelContext.container
            )
        }
        let fields = await HeroStageFields.resolve(
            for: content, store: store, provider: provider, ratings: stageRatingsService,
            ratingsGeneration: mdblistKeyGeneration
        )
        var item: CatalogItem
        switch content {
        case .movie(let channel), .xtreamSeries(let channel):
            item = catalogItem(for: channel, store: store, backdropURL: fields.backdropURL).withTitle(fields.title)
        case .m3uSeries(let series):
            item = seriesCatalogItem(for: series, store: store).withTitle(fields.title)
            if let backdrop = fields.backdropURL { item = item.withBackdrop(backdrop) }
        }
        if let known = known.known { item = item.withProviderBackdrop(known) }
        var slide = HeroSlide(id: id, content: content, item: item, stageGroupTitle: groupTitle, providerValues: provider)
        slide.adopt(fields)
        return slide
    }
}
