import Foundation

/// Quellen-neutraler Metadaten-Wert — bewusst ohne Xtream-/TMDB-spezifische Felder, damit
/// spätere Anreicherungsquellen (TMDB & Co., siehe ADR 0001) denselben Typ befüllen können,
/// ohne dass die UI angepasst werden muss.
public struct ItemMetadata: Sendable, Equatable {
    public let title: String?
    public let posterURL: String?
    public let plot: String?
    public let year: Int?
    public let rating: String?
    public let genre: String?
    /// Die Herkunft bleibt beim Zusammenführen erhalten, damit frische Anreicherung den Anbieter nicht verdrängt.
    public let genreIsEnriched: Bool
    public let durationSeconds: Int?
    public let tmdbID: Int?
    /// Additiv (B-311, TMDB-Anreicherung) — `nil` bei allen bisherigen Providern/Aufrufern,
    /// die dieses Feld nicht kennen (Default hält den bisherigen Init-Aufruf kompatibel).
    public let backdropURL: String?
    /// B-856: Besetzung und Regie vom Anbieter, roh wie vom Panel. `MetadataPriority`
    /// macht daraus die Anzeige.
    public let cast: String?
    public let director: String?
    /// B-889: Querbild des Anbieters (`backdrop_path`). Bewusst ein eigenes Feld: `backdropURL`
    /// bleibt der Anreicherung (TMDB) vorbehalten, weil die Film-Detailseite es als Plakat-Rückfall nutzt.
    public let providerBackdropURL: String?

    public init(
        title: String?,
        posterURL: String?,
        plot: String?,
        year: Int?,
        rating: String?,
        genre: String?,
        durationSeconds: Int?,
        tmdbID: Int?,
        backdropURL: String? = nil,
        genreIsEnriched: Bool = false,
        cast: String? = nil,
        director: String? = nil,
        providerBackdropURL: String? = nil
    ) {
        self.title = title
        self.posterURL = posterURL
        self.plot = plot
        self.year = year
        self.rating = rating
        self.genre = genre
        self.genreIsEnriched = genreIsEnriched
        self.durationSeconds = durationSeconds
        self.tmdbID = tmdbID
        self.backdropURL = backdropURL
        self.cast = cast
        self.director = director
        self.providerBackdropURL = providerBackdropURL
    }
    /// Anbieterwerte gewinnen; nur ein bereits angereichertes Genre darf durch den neuen Stand ersetzt werden.
    public func displayGenre(enrichedGenre: String?) -> String? {
        genreIsEnriched ? (enrichedGenre ?? genre) : (genre ?? enrichedGenre)
    }
}
