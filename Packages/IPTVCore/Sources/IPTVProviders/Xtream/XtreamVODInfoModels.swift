import Foundation

/// `info`-Block innerhalb von `get_vod_info` — Film-Metadaten. Alle Felder optional (Panels
/// variieren stark), Wrapper übernehmen die tolerante Zahl/String-Dekodierung (siehe `XtreamCoding`).
public struct XtreamVODDetail: Codable, Sendable, Equatable {
    public let name: String?
    public let plot: String?
    /// Panels variieren: `movie_image` / `cover_big` — beide abbilden, der Provider nimmt das erste non-nil.
    public let movieImage: String?
    public let coverBig: String?
    public let genre: String?
    @StringOrNumberOptional public var rating: String?
    /// Rohformat, z.B. "2019-05-01" — das Jahr extrahiert der Metadaten-Provider daraus.
    public let releaseDate: String?
    @IntOrStringOptional public var durationSecs: Int?
    @IntOrStringOptional public var tmdbID: Int?
    /// B-856: Besetzung und Regie. Panels führen die Besetzung unter `cast`, `actors` oder beiden.
    /// Tolerant dekodiert: Ein unerwarteter Typ darf nicht die ganze Detailseite kosten.
    @StringOrNumberOptional public var cast: String?
    @StringOrNumberOptional public var actors: String?
    @StringOrNumberOptional public var director: String?
    /// B-889: Querbild-Adressen laut Panel (`backdrop_path`), in Anbieter-Reihenfolge.
    @StringListOrString public var backdropPath: [String]

    /// Erste brauchbare Querbild-Adresse (http/https mit Host), sonst `nil`.
    public var backdropURL: String? { XtreamBackdrop.firstUsableURL(in: backdropPath) }

    enum CodingKeys: String, CodingKey {
        case name
        case plot
        case movieImage = "movie_image"
        case coverBig = "cover_big"
        case genre
        case rating
        case releaseDate = "releasedate"
        case durationSecs = "duration_secs"
        case tmdbID = "tmdb_id"
        case cast
        case actors
        case director
        case backdropPath = "backdrop_path"
    }

    public init(
        name: String?,
        plot: String?,
        movieImage: String?,
        coverBig: String?,
        genre: String?,
        rating: String?,
        releaseDate: String?,
        durationSecs: Int?,
        tmdbID: Int?,
        cast: String? = nil,
        actors: String? = nil,
        director: String? = nil,
        backdropPath: [String] = []
    ) {
        self.name = name
        self.plot = plot
        self.movieImage = movieImage
        self.coverBig = coverBig
        self.genre = genre
        self._rating = StringOrNumberOptional(wrappedValue: rating)
        self.releaseDate = releaseDate
        self._durationSecs = IntOrStringOptional(wrappedValue: durationSecs)
        self._tmdbID = IntOrStringOptional(wrappedValue: tmdbID)
        self._cast = StringOrNumberOptional(wrappedValue: cast)
        self._actors = StringOrNumberOptional(wrappedValue: actors)
        self._director = StringOrNumberOptional(wrappedValue: director)
        self._backdropPath = StringListOrString(wrappedValue: backdropPath)
    }
}

/// `movie_data`-Block innerhalb von `get_vod_info`.
public struct XtreamVODMovieData: Codable, Sendable, Equatable {
    public let containerExtension: String?

    enum CodingKeys: String, CodingKey {
        case containerExtension = "container_extension"
    }

    public init(containerExtension: String?) {
        self.containerExtension = containerExtension
    }
}

/// Antwort auf `action=get_vod_info&vod_id=`.
public struct XtreamVODInfo: Codable, Sendable, Equatable {
    public let info: XtreamVODDetail?
    public let movieData: XtreamVODMovieData?

    enum CodingKeys: String, CodingKey {
        case info
        case movieData = "movie_data"
    }

    public init(info: XtreamVODDetail?, movieData: XtreamVODMovieData?) {
        self.info = info
        self.movieData = movieData
    }

    /// B-523: Panels liefern `info` (und teils `movie_data`) für Titel OHNE Metadaten als leeres
    /// Array `[]` statt Objekt/`null`. Die synthetisierte Dekodierung wirft dann einen Typ-Mismatch
    /// (Array statt Objekt) → „Die Antwort der Quelle konnte nicht gelesen werden." auf der
    /// Detailseite. Behandelt wird GENAU dieses leere-Array-Sentinel als `nil`; andere Decode-Fehler
    /// (z. B. ein Objekt mit einem unerwartet typisierten Feld) propagieren weiter, statt still
    /// gültige Metadaten zu verwerfen.
    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        info = try Self.decodeBlockToleratingEmptyArray(XtreamVODDetail.self, forKey: .info, in: container)
        movieData = try Self.decodeBlockToleratingEmptyArray(
            XtreamVODMovieData.self, forKey: .movieData, in: container
        )
    }

    /// Dekodiert einen Objekt-Block. Ein leeres Array (`[]`, Xtream-Sentinel für „keine Metadaten")
    /// wird zu `nil`; fehlt/`null` ebenso. JEDER andere Decode-Fehler propagiert (kein stilles
    /// Verwerfen eines nur teilweise fehlerhaften Objekts).
    private static func decodeBlockToleratingEmptyArray<T: Decodable>(
        _ type: T.Type, forKey key: CodingKeys, in container: KeyedDecodingContainer<CodingKeys>
    ) throws -> T? {
        guard container.contains(key) else { return nil }
        if try container.decodeNil(forKey: key) { return nil }
        do {
            return try container.decode(T.self, forKey: key)
        } catch {
            // Nur das leere-Array-Sentinel abfangen: als Array lesbar UND ohne Elemente.
            if let array = try? container.nestedUnkeyedContainer(forKey: key), array.count == 0 {
                return nil
            }
            throw error
        }
    }
}
