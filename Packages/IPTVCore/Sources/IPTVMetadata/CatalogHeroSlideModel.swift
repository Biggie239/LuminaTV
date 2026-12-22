import Foundation

/// Ein fertiger Kopfplatz, wie ihn die Oberfläche braucht.
///
/// **Wert und nicht Verweis:** Der Kopf wird EINMAL fertig gebaut und dann gesetzt (Plan
/// Abschnitt 5) — kein zweiter Durchgang, der sichtbar umsortiert. Das ist bewusst anders als die
/// Startseite mit ihrem Cache- und Warm-Pass: Ein Tausch im ersten Element des Bildschirms wäre
/// genau das Ruckeln, das dieses Vorhaben vermeiden soll.
///
/// Liegt im Paket und ist `Codable`, weil der fertige Kopf als Datei auf dem Gerät liegt
/// (`CatalogHeroFileStore`).
public struct CatalogHeroSlideModel: Identifiable, Equatable, Sendable, Codable {
    public let id: String
    /// Das fertige Sprungziel. Ein Fehltreffer ist hier nicht konstruierbar — die Zusage „kein
    /// toter Tipp" trägt der Typ, nicht eine Prüfung an der Tippstelle.
    public let target: CatalogHeroTarget
    /// `nil` nur im Ausnahmefall „kein Kandidat hat ein Plakat" (Plan 4.4 Nr. 5).
    public let posterURL: String?
    public let title: String
    /// Kategorie des Titels — der Untertitel, wenn keine Beschreibung vorliegt.
    public let categoryTitle: String?
    public let overview: String?
    public let ratingText: String?
    public let yearText: String?
    public let genreText: String?
    /// Aus welchem Topf dieser Platz stammt. Reist nur für die Abnahmemessung mit (Plan 10.3) und
    /// wird nie angezeigt — der Kopf sagt nirgends „neu" oder „beliebt".
    public let pot: CatalogHeroPot
    /// Das TMDB-Werk, dessen Angaben dieser Platz trägt; `nil`, wenn alles vom Anbieter stammt. Alle Felder eines Platzes
    /// gehören zum selben Werk (B-972).
    public let workID: Int?

    public init(
        id: String,
        target: CatalogHeroTarget,
        posterURL: String?,
        title: String,
        categoryTitle: String?,
        overview: String?,
        ratingText: String?,
        yearText: String?,
        genreText: String?,
        pot: CatalogHeroPot,
        workID: Int? = nil
    ) {
        self.id = id
        self.target = target
        self.posterURL = posterURL
        self.title = title
        self.categoryTitle = categoryTitle
        self.overview = overview
        self.ratingText = ratingText
        self.yearText = yearText
        self.genreText = genreText
        self.pot = pot
        self.workID = workID
    }

    /// Derselbe Platz mit dem Titel seines Werks.
    public func titled(_ title: String) -> CatalogHeroSlideModel {
        CatalogHeroSlideModel(
            id: id, target: target, posterURL: posterURL, title: title, categoryTitle: categoryTitle, overview: overview,
            ratingText: ratingText, yearText: yearText, genreText: genreText, pot: pot, workID: workID
        )
    }
}
