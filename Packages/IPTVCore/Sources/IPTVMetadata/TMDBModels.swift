import Foundation
import IPTVModels

/// Was die TMDB-Anreicherung über ein Werk weiß (B-902) — der Wert über die Aktor-Grenze statt
/// des `@Model`-Objekts (ADR-0002-Muster). **Nicht verdrahtet** bis PR 4a.
///
/// Beide Fassungen des Textes stehen nebeneinander; welche gilt, entscheidet `PlotSelection`.
/// Die Wertung ist schon nach `ProviderRating.normalized` geformt; ob sie gilt, entscheidet die
/// Mindeststimmenzahl beim Lesen (Plan 5.3), nicht dieser Typ.
public struct TMDBTitleDetails: Sendable, Equatable {
    public let tmdbID: Int
    public let mediaType: TitleMediaType
    public let imdbID: String?
    public let posterURL: String?
    public let backdropURL: String?
    public let plotDeu: String?
    public let plotEng: String?
    public let genre: String?
    public let year: Int?
    public let rating: String?
    public let voteCount: Int?
    /// Titel in der Inhaltssprache des Abrufs; `nil`, wenn TMDB keine Übersetzung kennt (B-975).
    public let matchedTitle: String?
    public let matchedOriginalTitle: String?
    /// `true` nur nach dem Detailabruf; Such- und Kurzabrufe sind Teil-Zeilen.
    public let hasFullDetails: Bool
    /// Inhaltssprache (`MetadataContentLanguage.rawValue`), in der Poster und Szenenbild geholt
    /// wurden. `nil`, wenn der Aufrufer sie nicht nennt — der Speicher nimmt dann die aktuelle.
    public let artworkLanguage: String?

    public init(
        tmdbID: Int,
        mediaType: TitleMediaType,
        imdbID: String? = nil,
        posterURL: String? = nil,
        backdropURL: String? = nil,
        plotDeu: String? = nil,
        plotEng: String? = nil,
        genre: String? = nil,
        year: Int? = nil,
        rating: String? = nil,
        voteCount: Int? = nil,
        matchedTitle: String? = nil,
        matchedOriginalTitle: String? = nil,
        hasFullDetails: Bool = false,
        artworkLanguage: String? = nil
    ) {
        self.tmdbID = tmdbID
        self.mediaType = mediaType
        self.imdbID = imdbID
        self.posterURL = posterURL
        self.backdropURL = backdropURL
        self.plotDeu = plotDeu
        self.plotEng = plotEng
        self.genre = genre
        self.year = year
        self.rating = rating
        self.voteCount = voteCount
        self.matchedTitle = matchedTitle
        self.matchedOriginalTitle = matchedOriginalTitle
        self.hasFullDetails = hasFullDetails
        self.artworkLanguage = artworkLanguage
    }

    /// Die Beschreibung in der Inhaltssprache — die Reihenfolge steht an `PlotSelection`.
    public func plot(contentLanguage: MetadataContentLanguage, providerText: String? = nil) -> String? {
        PlotSelection.select(
            contentLanguage: contentLanguage,
            tmdbTexts: [.deu: plotDeu, .eng: plotEng].compactMapValues { $0 },
            providerText: providerText
        )
    }
}

/// Ein Treffer aus `search/movie` beziehungsweise `search/tv`. Trägt schon alles, was eine Kachel
/// braucht (Poster, Szenenbild, Jahr, Wertung, Text in der Inhaltssprache) — der Kartenpfad
/// braucht deshalb nach der Suche keinen weiteren Abruf.
public struct TMDBSearchHit: Sendable, Equatable {
    public let id: Int
    public let mediaType: TitleMediaType
    public let title: String?
    public let originalTitle: String?
    /// Sprachcode des Originals („fr“), `nil` ohne Angabe.
    public let originalLanguage: String?
    public let year: Int?
    public let posterURL: String?
    public let backdropURL: String?
    public let overview: String?
    public let rating: String?
    public let voteCount: Int?

    public init(
        id: Int, mediaType: TitleMediaType, title: String?, originalTitle: String? = nil,
        originalLanguage: String? = nil, year: Int? = nil,
        posterURL: String? = nil, backdropURL: String? = nil, overview: String? = nil,
        rating: String? = nil, voteCount: Int? = nil
    ) {
        self.id = id
        self.mediaType = mediaType
        self.title = title
        self.originalTitle = originalTitle
        self.originalLanguage = originalLanguage
        self.year = year
        self.posterURL = posterURL
        self.backdropURL = backdropURL
        self.overview = overview
        self.rating = rating
        self.voteCount = voteCount
    }
}

extension TMDBSearchHit: TitleMatchCandidate {
    public var matchID: Int { id }
    public var matchYear: Int? { year }
    public var matchNames: [String] { [title, originalTitle].compactMap { $0 } }
}

/// Die reichen Angaben der Detailseite aus dem einen Detailabruf (B-902): Besetzung, Regie,
/// Drehbuch, Laufzeit, Altersfreigabe. Wird mit eigenem Abrufzeitpunkt lokal gespeichert.
public struct TMDBRichDetail: Sendable, Equatable, Codable {
    /// Die ersten zwölf Schauspieler in der Reihenfolge von TMDB.
    public let cast: [CastMember]
    public let director: String?
    public let writers: [String]
    public let runtimeMinutes: Int?
    /// Die Altersfreigabe als Anzeigewert („16", „TV-MA").
    public let ageRating: String?
    /// Woher `ageRating` stammt: `"DE"` (FSK) oder bei Serien ersatzweise `"US"` (F15, wie 1.1).
    /// Eine US-Einstufung ist keine FSK und darf nicht so beschriftet werden.
    public let ageRatingRegion: String?

    public init(
        cast: [CastMember], director: String?, writers: [String], runtimeMinutes: Int?,
        ageRating: String?, ageRatingRegion: String?
    ) {
        self.cast = cast
        self.director = director
        self.writers = writers
        self.runtimeMinutes = runtimeMinutes
        self.ageRating = ageRating
        self.ageRatingRegion = ageRating == nil ? nil : ageRatingRegion
    }

    /// Die Detailseite zeigt eine Foto-Reihe, keine Abspannliste.
    static let maximumCast = 12
}

/// Ergebnis des einen Detailabrufs: die Werkzeile **und** die reichen Angaben.
public struct TMDBFullDetail: Sendable, Equatable {
    public let details: TMDBTitleDetails
    public let rich: TMDBRichDetail
}

extension TitleMediaType {
    /// Pfadsegment bei TMDB (`movie`, `tv`) — zufällig gleich dem `rawValue`, bewusst eigens benannt.
    var tmdbPathSegment: String {
        switch self {
        case .movie: "movie"
        case .tv: "tv"
        }
    }
}
