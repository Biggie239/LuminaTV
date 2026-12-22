import Foundation

/// Eintrag aus `get_series` (Serien-Übersicht, analog zu VOD-Streams).
public struct XtreamSeries: Codable, Sendable, Equatable, Identifiable {
    @IntOrStringOptional public var num: Int?
    public let name: String?
    @IntOrString public var seriesID: Int
    public let cover: String?
    @StringOrNumberOptional public var categoryID: String?
    public let plot: String?
    /// B-602: Änderungszeitpunkt der Serie laut Panel. **Das Gegenstück zu `added` bei Filmen —
    /// aber mit anderer Bedeutung:** Die Serien-Übersicht kennt kein „eingestellt am", nur ein
    /// „zuletzt geändert am". Eine Serie gilt damit auch dann als neu, wenn das Panel lediglich
    /// eine Folge nachgetragen hat (Produktentscheid 2026-07-31: die Markierung heißt bei Serien
    /// „hier gibt es etwas Neues", nicht „Erstlisting").
    ///
    /// `@StringOrNumberOptional` wie `categoryID`: Panels liefern den Wert mal als Zahl, mal als
    /// Zeichenkette — und inhaltlich mal Unix-Sekunden, mal ein Datum im Textformat. Die
    /// Auswertung übernimmt `ImportMapping.providerModifiedDate(from:)`.
    @StringOrNumberOptional public var lastModified: String?
    /// TMDB-Kennung laut Panel, falls die Übersicht sie mitliefert — siehe
    /// `CachedChannel.providerTMDBID`.
    @TMDBNumberOrString public var tmdbID: Int?
    /// Wertung laut Panel (B-835), je nach Panel als String oder Zahl — wie
    /// `XtreamVODStream.rating`. Die Auswertung übernimmt `ProviderRating.normalized`.
    @StringOrNumberOptional public var rating: String?
    /// Erwachsenen-Kennzeichen laut Panel (`is_adult`, B-876) — wie bei Filmen Zahl oder Text,
    /// fehlend oder unlesbar heißt „nicht gekennzeichnet".
    @IntOrStringOptional public var isAdult: Int?

    enum CodingKeys: String, CodingKey {
        case num
        case name
        case seriesID = "series_id"
        case cover
        case categoryID = "category_id"
        case plot
        case lastModified = "last_modified"
        case tmdbID = "tmdb"
        case rating
        case isAdult = "is_adult"
    }

    public var id: Int { seriesID }

    public init(
        num: Int?,
        name: String?,
        seriesID: Int,
        cover: String?,
        categoryID: String?,
        plot: String?,
        lastModified: String? = nil,
        tmdbID: Int? = nil,
        rating: String? = nil,
        isAdult: Int? = nil
    ) {
        self._isAdult = IntOrStringOptional(wrappedValue: isAdult)
        self._tmdbID = TMDBNumberOrString(wrappedValue: tmdbID)
        self._rating = StringOrNumberOptional(wrappedValue: rating)
        self._num = IntOrStringOptional(wrappedValue: num)
        self.name = name
        self._seriesID = IntOrString(wrappedValue: seriesID)
        self.cover = cover
        self.categoryID = categoryID
        self.plot = plot
        self.lastModified = lastModified
    }
}

/// `info`-Block innerhalb von `get_series_info` — Serien-Metadaten.
public struct XtreamSeriesDetail: Codable, Sendable, Equatable {
    public let name: String?
    public let cover: String?
    public let plot: String?
    public let cast: String?
    public let genre: String?
    @StringOrNumberOptional public var categoryID: String?
    /// TMDB-ID der Serie, falls das Panel sie mitliefert (additiv, B-311/B-312 — viele Panels
    /// senden dieses Feld gar nicht, daher defensiv optional statt eines eigenen Fehlerfalls).
    @TMDBNumberOrString public var tmdbID: Int?
    /// B-840: Wertung laut Panel, je nach Panel Text oder Zahl — Auswertung über
    /// `ProviderRating.normalized`, wie bei Filmen.
    @StringOrNumberOptional public var rating: String?
    /// B-840: Erscheinungsdatum laut Panel. Panels schreiben den Schlüssel verschieden
    /// (`releaseDate` oder `release_date`); gelesen wird über `releaseYear`. Tolerant wie
    /// `rating`: Eine Zahl oder ein unlesbarer Wert ergibt `nil`, statt die ganze
    /// Serien-Antwort samt Folgenliste scheitern zu lassen.
    @StringOrNumberOptional public var releaseDate: String?
    @StringOrNumberOptional public var releaseDateSnakeCase: String?
    /// B-889: Querbild-Adressen laut Panel (`backdrop_path`), in Anbieter-Reihenfolge.
    @StringListOrString public var backdropPath: [String]

    /// Erste brauchbare Querbild-Adresse (http/https mit Host), sonst `nil`.
    public var backdropURL: String? { XtreamBackdrop.firstUsableURL(in: backdropPath) }

    enum CodingKeys: String, CodingKey {
        case name
        case cover
        case plot
        case cast
        case genre
        case categoryID = "category_id"
        case tmdbID = "tmdb"
        case rating
        case releaseDate
        case releaseDateSnakeCase = "release_date"
        case backdropPath = "backdrop_path"
    }

    /// Jahr aus dem Erscheinungsdatum („2019-05-01" → 2019), wie beim Film
    /// (`XtreamVODMetadataProvider`). `nil`, wenn keines der beiden Felder mit einer Jahreszahl
    /// beginnt.
    public var releaseYear: Int? {
        for raw in [releaseDate, releaseDateSnakeCase] {
            guard let raw, raw.count >= 4, let year = Int(raw.prefix(4)), (1801...2100).contains(year) else {
                continue
            }
            return year
        }
        return nil
    }

    public init(
        name: String?,
        cover: String?,
        plot: String?,
        cast: String?,
        genre: String?,
        categoryID: String?,
        tmdbID: Int? = nil,
        rating: String? = nil,
        releaseDate: String? = nil,
        backdropPath: [String] = []
    ) {
        self._rating = StringOrNumberOptional(wrappedValue: rating)
        self._releaseDate = StringOrNumberOptional(wrappedValue: releaseDate)
        self._releaseDateSnakeCase = StringOrNumberOptional(wrappedValue: nil)
        self._backdropPath = StringListOrString(wrappedValue: backdropPath)
        self.name = name
        self.cover = cover
        self.plot = plot
        self.cast = cast
        self.genre = genre
        self.categoryID = categoryID
        self._tmdbID = TMDBNumberOrString(wrappedValue: tmdbID)
    }
}

/// Eintrag aus `seasons` innerhalb von `get_series_info`.
public struct XtreamSeason: Codable, Sendable, Equatable, Identifiable {
    @IntOrStringOptional public var seasonNumber: Int?
    public let name: String?
    public let overview: String?
    public let cover: String?
    public let airDate: String?

    enum CodingKeys: String, CodingKey {
        case seasonNumber = "season_number"
        case name
        case overview
        case cover
        case airDate = "air_date"
    }

    public var id: Int { seasonNumber ?? 0 }

    public init(seasonNumber: Int?, name: String?, overview: String?, cover: String?, airDate: String?) {
        self._seasonNumber = IntOrStringOptional(wrappedValue: seasonNumber)
        self.name = name
        self.overview = overview
        self.cover = cover
        self.airDate = airDate
    }
}

/// Optionaler `info`-Block einer Episode innerhalb von `get_series_info`.
public struct XtreamEpisodeInfo: Codable, Sendable, Equatable {
    public let image: String?
    public let plot: String?
    @IntOrStringOptional public var durationSeconds: Int?
    public let duration: String?

    enum CodingKeys: String, CodingKey {
        case image = "movie_image"
        case plot
        case durationSeconds = "duration_secs"
        case duration
    }

    public init(image: String?, plot: String?, durationSeconds: Int?, duration: String?) {
        self.image = image
        self.plot = plot
        self._durationSeconds = IntOrStringOptional(wrappedValue: durationSeconds)
        self.duration = duration
    }
}

/// Eintrag aus `episodes["<seasonNumber>"]` innerhalb von `get_series_info`.
/// `id` ist bei Xtream die Episode-/Stream-ID (String ODER Zahl je nach Panel).
public struct XtreamEpisode: Codable, Sendable, Equatable, Identifiable {
    @IntOrStringOptional public var id: Int?
    @IntOrStringOptional public var episodeNum: Int?
    public let title: String?
    public let containerExtension: String?
    @IntOrStringOptional public var season: Int?
    public let info: XtreamEpisodeInfo?

    enum CodingKeys: String, CodingKey {
        case id
        case episodeNum = "episode_num"
        case title
        case containerExtension = "container_extension"
        case season
        case info
    }

    public init(
        id: Int?,
        episodeNum: Int?,
        title: String?,
        containerExtension: String?,
        season: Int?,
        info: XtreamEpisodeInfo? = nil
    ) {
        self._id = IntOrStringOptional(wrappedValue: id)
        self._episodeNum = IntOrStringOptional(wrappedValue: episodeNum)
        self.title = title
        self.containerExtension = containerExtension
        self._season = IntOrStringOptional(wrappedValue: season)
        self.info = info
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        _id = try container.decode(IntOrStringOptional.self, forKey: .id)
        _episodeNum = try container.decode(IntOrStringOptional.self, forKey: .episodeNum)
        title = try container.decodeIfPresent(String.self, forKey: .title)
        containerExtension = try container.decodeIfPresent(String.self, forKey: .containerExtension)
        _season = try container.decode(IntOrStringOptional.self, forKey: .season)

        // Einige Panels liefern `info` gar nicht oder in einer abweichenden Form. Solche
        // Providerdaten dürfen die weiterhin abspielbare Episode nicht unbrauchbar machen.
        info = (try? container.decodeIfPresent(XtreamEpisodeInfo.self, forKey: .info)) ?? nil
    }
}

/// Antwort auf `action=get_series_info&series_id=`.
/// `episodes` ist bei Xtream ein Dictionary, dessen Keys die Season-Nummer als String sind
/// (z.B. `"1": [...]`) — hier auf `[Int: [XtreamEpisode]]` normalisiert, nicht-numerische
/// oder fehlerhafte Keys werden übersprungen statt zu crashen.
public struct XtreamSeriesInfo: Codable, Sendable, Equatable {
    public let info: XtreamSeriesDetail?
    public let seasons: [XtreamSeason]?
    public let episodesBySeasonNumber: [Int: [XtreamEpisode]]

    enum CodingKeys: String, CodingKey {
        case info
        case seasons
        case episodes
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        info = try container.decodeIfPresent(XtreamSeriesDetail.self, forKey: .info)
        seasons = try container.decodeIfPresent([XtreamSeason].self, forKey: .seasons)

        // `episodes` ist normal ein Dict (`{"1": [...]}`), manche Panels senden aber `[]` (leeres
        // Array) für Serien ohne Episoden — `try?` behandelt das (und andere unerwartete Formen)
        // als „keine Episoden" statt den ganzen seriesInfo-Decode scheitern zu lassen.
        if let rawEpisodes = try? container.decodeIfPresent([String: [XtreamEpisode]].self, forKey: .episodes) {
            episodesBySeasonNumber = Dictionary(uniqueKeysWithValues: rawEpisodes.compactMap { key, value in
                guard let seasonNumber = Int(key) else { return nil }
                return (seasonNumber, value)
            })
        } else {
            episodesBySeasonNumber = [:]
        }
    }

    public init(info: XtreamSeriesDetail?, seasons: [XtreamSeason]?, episodesBySeasonNumber: [Int: [XtreamEpisode]]) {
        self.info = info
        self.seasons = seasons
        self.episodesBySeasonNumber = episodesBySeasonNumber
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encodeIfPresent(info, forKey: .info)
        try container.encodeIfPresent(seasons, forKey: .seasons)
        let rawEpisodes = Dictionary(uniqueKeysWithValues: episodesBySeasonNumber.map { (String($0.key), $0.value) })
        try container.encode(rawEpisodes, forKey: .episodes)
    }
}
