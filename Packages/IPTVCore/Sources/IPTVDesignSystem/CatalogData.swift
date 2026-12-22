import Foundation

/// Nur noch Filter-Defaults für `GenreChipRow`. Die früheren Mock-Kataloge und Rails sind
/// mit den toten Mock-Screens und `ContentRailView` entfallen (B-494).
public enum CatalogData {
    public static let genreFilters = ["Alle", "Action", "Drama", "Sci-Fi", "Thriller", "Komödie", "Horror"]
}

/// Pure Darstellungsentscheidung für die Filterpillen. Ein einzelner Serien-Kontext bleibt
/// sichtbar, löst aber bewusst keinen Filter aus: Die Pille erklärt nur den aktuellen Bestand.
public struct CatalogFilterPresentation: Sendable, Equatable {
    public let options: [String]
    public let selection: String
    public let isVisible: Bool
    public let appliesFilter: Bool

    public static func make(
        options: [String],
        allLabel: String,
        keepsSingleOptionVisible: Bool
    ) -> CatalogFilterPresentation? {
        guard !options.isEmpty else { return nil }
        if options.count == 1 {
            guard let option = options.first else { return nil }
            return CatalogFilterPresentation(
                options: [option], selection: option,
                isVisible: keepsSingleOptionVisible,
                appliesFilter: !keepsSingleOptionVisible
            )
        }
        return CatalogFilterPresentation(
            options: [allLabel] + options, selection: allLabel,
            isVisible: true, appliesFilter: true
        )
    }
}
