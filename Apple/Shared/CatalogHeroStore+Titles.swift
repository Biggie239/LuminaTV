import Foundation
import IPTVDesignSystem
import IPTVMetadata
import IPTVModels

/// **Titel und Zuordnung der Kopfplätze** (B-975, B-972): dieselbe Antwort wie auf der Detailseite des Ziels.
extension CatalogHeroStore {
    /// Ein Platz in der Anzeige (B-975): mit dem Titel der besuchten Detailseite, sonst wie gebaut. Gemerkte und
    /// gespeicherte Plätze sind älter als ein Besuch. Zeigt die Seite ein **anderes Werk**, folgt ihr der ganze Platz (B-972).
    func shown(_ slide: CatalogHeroSlideModel) -> CatalogHeroSlideModel {
        guard let visited = artwork.visitedDetail(for: slide.target) else { return slide }
        guard let other = visited.otherWork(than: slide.workID, hasForeignPoster: hasUnassignedPoster(slide)) else { return slide.titled(visited.title) }
        return replacing(slide, with: other.match).titled(visited.title)
    }

    /// Über die eine Leseregel des Laders: Mit Anbieter-Kennung liest der Kopf
    /// die Zeile seines Titels, nicht die irgendeines Gleichnamigen. Das Tor („kein Nachschlag-Plakat
    /// möglich → keine Zeile") bleibt das des Plakat-Wegs.
    func cachedMatch(for target: CatalogHeroTarget) async -> TMDBMatch? {
        guard let identity = posterIdentity(of: target) else { return nil }
        return await HeroStageFields.cachedMatch(for: identity, store: artwork, provider: await storedProviderValues(of: target))
    }

    private func posterIdentity(of target: CatalogHeroTarget) -> EnrichmentIdentity? {
        switch target {
        case let .movie(versions), let .xtreamSeries(versions): artwork.posterIdentity(for: versions.first)
        case let .m3uSeries(versions): artwork.posterIdentity(seriesTitle: versions.first.displayTitle)
        }
    }

    /// Damit ordnet die Detailseite zu, und nur damit findet der Kopf nach einem Neustart deren Zeile (B-972).
    private func storedProviderValues(of target: CatalogHeroTarget) async -> HeroProviderValues {
        switch target {
        case let .movie(versions), let .xtreamSeries(versions):
            await HeroProviderValues.storedIdentity(
                kind: versions.first.kind, sourceID: versions.first.sourceID, streamID: versions.first.streamID,
                container: container
            )
        case .m3uSeries: HeroProviderValues()
        }
    }

    /// Entsteht der Platz aus dieser Zuordnung statt aus dem Trendeintrag? Ohne Trendeintrag immer.
    func belongsToOtherWork(_ match: TMDBMatch, than entry: TrendingEntry?) -> Bool {
        guard let entry else { return true }
        return match.quality == .trusted && entry.id != match.details.tmdbID
    }

    /// Ein Platz ganz aus dieser Zuordnung, Lücken nur vom Anbieter desselben Eintrags.
    func model(for slide: CatalogHeroSlide, showing match: TMDBMatch) -> CatalogHeroSlideModel {
        let candidate = slide.candidate
        return model(
            id: slide.id, target: candidate.target, categoryTitle: candidate.groupTitle.map(TitleSanitizer.displayTitle),
            pot: candidate.pot, showing: match
        )
    }

    /// Ohne Werk, aber mit einem Plakat, das nicht vom Anbieter dieses Eintrags stammt: Wessen es ist, steht nicht fest.
    private func hasUnassignedPoster(_ slide: CatalogHeroSlideModel) -> Bool {
        guard slide.workID == nil, let poster = slide.posterURL else { return false }
        return switch slide.target {
        case let .movie(versions), let .xtreamSeries(versions): poster != versions.first.logoURL
        case let .m3uSeries(versions): poster != versions.first.logoURL
        }
    }

    private func replacing(_ slide: CatalogHeroSlideModel, with match: TMDBMatch) -> CatalogHeroSlideModel {
        model(id: slide.id, target: slide.target, categoryTitle: slide.categoryTitle, pot: slide.pot, showing: match)
    }

    /// Das Plakat eines Platzes aus dieser Zuordnung. Bei schwacher geht das Anbieter-Cover vor; das Verzeichnisbild einer
    /// M3U-Serie ist keines (Plan 5.2) und nur der letzte Ersatz.
    func posterURL(of target: CatalogHeroTarget, showing match: TMDBMatch) -> String? {
        let poster = DisplayArtworkPriority.usable(match.details.posterURL)
            .flatMap { artwork.isPosterUnavailable($0) ? nil : $0 }
        switch target {
        case let .movie(versions), let .xtreamSeries(versions):
            let cover = artwork.effectiveProviderPosterURL(for: versions.first)
            return match.quality == .weak ? cover ?? poster : poster ?? cover
        case let .m3uSeries(versions):
            return poster ?? artwork.effectiveProviderPosterURL(versions.first.logoURL)
        }
    }

    private func model(
        id: String, target: CatalogHeroTarget, categoryTitle: String?, pot: CatalogHeroPot, showing match: TMDBMatch
    ) -> CatalogHeroSlideModel {
        let providerRating: String? = switch target {
        case let .movie(versions), let .xtreamSeries(versions): versions.first.providerRating
        case .m3uSeries: nil
        }
        return CatalogHeroSlideModel(
            id: id, target: target, posterURL: posterURL(of: target, showing: match),
            title: target.stageTitle(enriched: match),
            categoryTitle: categoryTitle,
            overview: match.details.plot(contentLanguage: .current).flatMap { $0.isEmpty ? nil : $0 },
            ratingText: TMDBCardRules.rating(match: match, providerRating: providerRating),
            yearText: TMDBCardRules.year(match: match, providerYear: nil).map(String.init),
            genreText: match.details.genre.flatMap { $0.isEmpty ? nil : $0 },
            pot: pot, workID: match.details.tmdbID
        )
    }

    /// **Gespeicherte Plätze mit dem Titel von heute** (B-972): Die Datei ist älter als der Besuch einer Detailseite, und
    /// deren Titel überlebt den Neustart nur im Bestand. Ersetzt wird nur durch eine vertrauenswürdige Zuordnung zum
    /// **selben Werk**. Zeigt sie auf ein anderes, passen auch Plakat und Angaben nicht mehr: `nil`, der Kopf wird neu gebaut.
    func retitled(_ file: CatalogHeroCacheFile) async -> CatalogHeroCacheFile? {
        var slides: [CatalogHeroSlideModel] = []
        for slide in file.slides {
            guard let match = await cachedMatch(for: slide.target), match.quality == .trusted else {
                slides.append(slide)
                continue
            }
            // Ohne Werk stammt alles vom Anbieter dieses Eintrags; der Titel seines Werks passt dazu.
            guard slide.workID == nil ? !hasUnassignedPoster(slide) : slide.workID == match.details.tmdbID else { return nil }
            slides.append(slide.titled(slide.target.stageTitle(enriched: match)))
        }
        return CatalogHeroCacheFile(key: file.key, builtAt: file.builtAt, slides: slides)
    }
}
