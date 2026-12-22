import Foundation
import IPTVModels
import IPTVSync

/// **Was von einem gespeicherten Kopf nach einer Katalog- oder Kategorieänderung noch gezeigt werden
/// darf** (B-980). Rein: Die aktuellen Zeilen liest `CatalogStoredRowsReader`.
///
/// Jede Fassung muss im aktuellen Katalog stehen (gleiche Kennung, Kategorie und Name), erlaubt sein
/// und in einer eingeblendeten Kategorie liegen; gezeigt wird sie in ihrer aktuellen Fassung, damit
/// kein Tipp auf eine Zeile von gestern führt. Fehlt die **erste** Fassung, fällt der ganze Platz:
/// Kennung, Kategoriezeile und Wertung stammen von ihr.
public enum CatalogHeroStoredCheck {
    /// Die Zeilen, die nachzuschlagen sind.
    public static func request(for slides: [CatalogHeroSlideModel]) -> CatalogStoredRowsRequest {
        var request = CatalogStoredRowsRequest()
        for slide in slides {
            switch slide.target {
            case let .movie(versions), let .xtreamSeries(versions):
                request.channels += versions.all.map(CatalogStoredRowIdentity.init)
            case let .m3uSeries(versions):
                request.series += versions.all.map(CatalogStoredRowIdentity.init)
            }
        }
        return request
    }

    public static func stillValid(
        _ slides: [CatalogHeroSlideModel], rows: CatalogStoredRows, isGroupHidden: (String?) -> Bool
    ) -> [CatalogHeroSlideModel] {
        slides.compactMap { slide in
            let target: CatalogHeroTarget? = switch slide.target {
            case let .movie(versions):
                current(versions, isGroupHidden: isGroupHidden) { rows.channels[.init($0)] }.map(CatalogHeroTarget.movie)
            case let .xtreamSeries(versions):
                current(versions, isGroupHidden: isGroupHidden) { rows.channels[.init($0)] }.map(CatalogHeroTarget.xtreamSeries)
            case let .m3uSeries(versions):
                current(versions, isGroupHidden: isGroupHidden) { rows.series[.init($0)] }.map(CatalogHeroTarget.m3uSeries)
            }
            return target.map(slide.replacingTarget)
        }
    }

    private static func current<Item: CatalogHeroGroupTitle>(
        _ versions: CatalogHeroVersions<Item>, isGroupHidden: (String?) -> Bool, row: (Item) -> Item?
    ) -> CatalogHeroVersions<Item>? {
        func permitted(_ item: Item) -> Item? {
            guard let found = row(item), !isGroupHidden(found.groupTitle) else { return nil }
            return found
        }
        guard let first = permitted(versions.first) else { return nil }
        return CatalogHeroVersions([first] + versions.others.compactMap(permitted))
    }
}

private extension CatalogHeroSlideModel {
    func replacingTarget(_ target: CatalogHeroTarget) -> CatalogHeroSlideModel {
        CatalogHeroSlideModel(
            id: id, target: target, posterURL: posterURL, title: title, categoryTitle: categoryTitle,
            overview: overview, ratingText: ratingText, yearText: yearText, genreText: genreText, pot: pot,
            workID: workID
        )
    }
}
