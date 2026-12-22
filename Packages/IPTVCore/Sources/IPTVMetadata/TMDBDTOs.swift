import Foundation
import IPTVModels

// Rohe TMDB-Antworten (intern). Defensiv: Fehlende Felder sind kein Fehler, sie liefern nichts.
// Leere Texte werden zu `nil`: Ein leeres `overview` darf einen
// vorhandenen Anbietertext nie überschreiben.

/// Fehler-Envelope `{"status_code":…,"status_message":…,"success":false}`.
struct TMDBStatusEnvelope: Decodable {
    let statusCode: Int?
    let success: Bool?

    enum CodingKeys: String, CodingKey {
        case statusCode = "status_code"
        case success
    }
}

struct TMDBGenreDTO: Decodable {
    let name: String?
}

/// Gemeinsame Felder von `movie/{id}`, `tv/{id}` und einem Element aus `search/*`.
struct TMDBTitleDTO: Decodable {
    let id: Int
    let title: String?
    let name: String?
    let originalTitle: String?
    let originalName: String?
    /// Sprachcode des Originals („fr“) — nur er verrät, ob `title` eine Übersetzung ist (B-975).
    let originalLanguage: String?
    let overview: String?
    let posterPath: String?
    let backdropPath: String?
    let releaseDate: String?
    let firstAirDate: String?
    let genres: [TMDBGenreDTO]?
    let voteAverage: Double?
    let voteCount: Int?
    /// Nur `movie/{id}` trägt die IMDb-Nummer direkt; Serien nur über `external_ids`.
    let imdbID: String?

    enum CodingKeys: String, CodingKey {
        case id, title, name, overview, genres
        case originalTitle = "original_title"
        case originalName = "original_name"
        case originalLanguage = "original_language"
        case posterPath = "poster_path"
        case backdropPath = "backdrop_path"
        case releaseDate = "release_date"
        case firstAirDate = "first_air_date"
        case voteAverage = "vote_average"
        case voteCount = "vote_count"
        case imdbID = "imdb_id"
    }

    var displayTitle: String? { tmdbNonEmpty(title ?? name) }
    var displayOriginalTitle: String? { tmdbNonEmpty(originalTitle ?? originalName) }

    /// Der Titel in der Inhaltssprache; `nil`, wenn TMDB nur den Originaltitel zurückgibt.
    func translatedTitle(_ language: MetadataContentLanguage) -> String? {
        TMDBTitleTranslation.translated(
            title: displayTitle, original: displayOriginalTitle, originalLanguage: originalLanguage,
            contentLanguage: language
        )
    }

    func year(mediaType: TitleMediaType) -> Int? {
        Self.year(fromDateString: mediaType == .movie ? releaseDate : firstAirDate)
    }

    /// `vote_average` als Anzeigewert — dieselbe Regel wie für Anbieter-Wertungen. 0 heißt „keine".
    var normalizedRating: String? {
        voteAverage.flatMap { ProviderRating.normalized(String($0)) }
    }

    var genreText: String? {
        tmdbNonEmpty((genres ?? []).compactMap { tmdbNonEmpty($0.name) }.joined(separator: ", "))
    }

    func searchHit(mediaType: TitleMediaType) -> TMDBSearchHit {
        TMDBSearchHit(
            id: id, mediaType: mediaType, title: displayTitle, originalTitle: displayOriginalTitle,
            originalLanguage: tmdbNonEmpty(originalLanguage), year: year(mediaType: mediaType),
            posterURL: TMDBClient.imageURL(path: posterPath, size: .poster),
            backdropURL: TMDBClient.imageURL(path: backdropPath, size: .backdrop),
            overview: tmdbNonEmpty(overview), rating: normalizedRating, voteCount: voteCount
        )
    }

    /// Teil-Zeile aus dem Kurzabruf. Der Text steht in der Spalte der Inhaltssprache.
    func partialDetails(mediaType: TitleMediaType, language: MetadataContentLanguage) -> TMDBTitleDetails {
        let text = tmdbNonEmpty(overview)
        return TMDBTitleDetails(
            tmdbID: id, mediaType: mediaType,
            imdbID: TMDBExternalIDsDTO.validIMDbID(imdbID),
            posterURL: TMDBClient.imageURL(path: posterPath, size: .poster),
            backdropURL: TMDBClient.imageURL(path: backdropPath, size: .backdrop),
            plotDeu: language == .german ? text : nil,
            plotEng: language == .english ? text : nil,
            genre: genreText, year: year(mediaType: mediaType),
            rating: normalizedRating, voteCount: voteCount,
            matchedTitle: translatedTitle(language), matchedOriginalTitle: displayOriginalTitle,
            hasFullDetails: false, artworkLanguage: language.rawValue
        )
    }

    /// „2019-05-01" → 2019. Unsinn oder Leeres → `nil`.
    static func year(fromDateString dateString: String?) -> Int? {
        guard let dateString, dateString.count >= 4, let year = Int(dateString.prefix(4)), year > 1800 else {
            return nil
        }
        return year
    }
}

struct TMDBResultsDTO: Decodable {
    let results: [TMDBTitleDTO]
}

// MARK: - Detailabruf mit Anhängen

struct TMDBCreditsDTO: Decodable {
    let cast: [TMDBCastDTO]?
    let crew: [TMDBCrewDTO]?
}

struct TMDBCastDTO: Decodable {
    let name: String?
    let character: String?
    let profilePath: String?

    enum CodingKeys: String, CodingKey {
        case name, character
        case profilePath = "profile_path"
    }
}

struct TMDBCrewDTO: Decodable {
    let name: String?
    let job: String?
}

struct TMDBReleaseDatesDTO: Decodable {
    let results: [TMDBReleaseDateCountryDTO]?
}

struct TMDBReleaseDateCountryDTO: Decodable {
    let countryCode: String?
    let releaseDates: [TMDBReleaseDateEntryDTO]?

    enum CodingKeys: String, CodingKey {
        case countryCode = "iso_3166_1"
        case releaseDates = "release_dates"
    }
}

struct TMDBReleaseDateEntryDTO: Decodable {
    let certification: String?
}

struct TMDBContentRatingsDTO: Decodable {
    let results: [TMDBContentRatingCountryDTO]?
}

struct TMDBContentRatingCountryDTO: Decodable {
    let countryCode: String?
    let rating: String?

    enum CodingKeys: String, CodingKey {
        case countryCode = "iso_3166_1"
        case rating
    }
}

struct TMDBExternalIDsDTO: Decodable {
    let imdbID: String?

    enum CodingKeys: String, CodingKey {
        case imdbID = "imdb_id"
    }

    /// Nur die Form `tt` + Ziffern gilt — ein Folgeabruf (2.0-6, 2.0-8) baut daraus Adressen.
    static func validIMDbID(_ raw: String?) -> String? {
        guard let raw = raw?.trimmingCharacters(in: .whitespaces), raw.hasPrefix("tt"), raw.count > 2,
              raw.dropFirst(2).allSatisfy(\.isASCIIDigit) else { return nil }
        return raw
    }
}

struct TMDBTranslationsDTO: Decodable {
    let translations: [TMDBTranslationDTO]?
}

struct TMDBTranslationDTO: Decodable {
    let languageCode: String?
    let countryCode: String?
    let data: TMDBTranslationDataDTO?

    enum CodingKeys: String, CodingKey {
        case languageCode = "iso_639_1"
        case countryCode = "iso_3166_1"
        case data
    }
}

struct TMDBTranslationDataDTO: Decodable {
    let title: String?
    let name: String?
    let overview: String?
}

/// Der Detailabruf: Basisfelder aus demselben Decoder, dazu die Anhänge.
struct TMDBFullDetailDTO: Decodable {
    let base: TMDBTitleDTO
    let credits: TMDBCreditsDTO?
    let runtime: Int?
    let episodeRunTime: [Int]?
    let releaseDates: TMDBReleaseDatesDTO?
    let contentRatings: TMDBContentRatingsDTO?
    let externalIDs: TMDBExternalIDsDTO?
    let translations: TMDBTranslationsDTO?

    enum CodingKeys: String, CodingKey, CaseIterable {
        case credits, runtime, translations
        case episodeRunTime = "episode_run_time"
        case releaseDates = "release_dates"
        case contentRatings = "content_ratings"
        case externalIDs = "external_ids"
    }

    /// **Ein kaputter Anhang ist ein Fehler, kein leeres Feld**: Mit `try?` ersetzte
    /// eine unlesbare Übersetzungsliste eine brauchbare Zeile als „vollständig" und verhinderte
    /// den Neuabruf bis zum Ablauf. `decodeIfPresent` lässt fehlende und `null`-Anhänge zu.
    init(from decoder: Decoder) throws {
        base = try TMDBTitleDTO(from: decoder)
        let container = try decoder.container(keyedBy: CodingKeys.self)
        // Ein Fehler-Envelope an der Stelle eines Anhangs ist kein leerer Anhang.
        for key in CodingKeys.allCases where container.contains(key) {
            if let envelope = try? container.decode(TMDBStatusEnvelope.self, forKey: key), envelope.success == false {
                throw DecodingError.dataCorruptedError(forKey: key, in: container, debugDescription: "Fehler-Envelope")
            }
        }
        credits = try container.decodeIfPresent(TMDBCreditsDTO.self, forKey: .credits)
        runtime = try container.decodeIfPresent(Int.self, forKey: .runtime)
        episodeRunTime = try container.decodeIfPresent([Int].self, forKey: .episodeRunTime)
        releaseDates = try container.decodeIfPresent(TMDBReleaseDatesDTO.self, forKey: .releaseDates)
        contentRatings = try container.decodeIfPresent(TMDBContentRatingsDTO.self, forKey: .contentRatings)
        externalIDs = try container.decodeIfPresent(TMDBExternalIDsDTO.self, forKey: .externalIDs)
        translations = try container.decodeIfPresent(TMDBTranslationsDTO.self, forKey: .translations)
    }

    func fullDetail(mediaType: TitleMediaType, language: MetadataContentLanguage) -> TMDBFullDetail {
        let baseText = tmdbNonEmpty(base.overview)
        // Die Übersetzung gewinnt; der Basistext steht nur für die Inhaltssprache des Abrufs ein.
        let german = translation(language: "de", preferredCountry: "DE")
        let english = translation(language: "en", preferredCountry: "US")
        let plotDeu = tmdbNonEmpty(german?.overview) ?? (language == .german ? baseText : nil)
        let plotEng = tmdbNonEmpty(english?.overview) ?? (language == .english ? baseText : nil)
        let details = TMDBTitleDetails(
            tmdbID: base.id, mediaType: mediaType,
            imdbID: TMDBExternalIDsDTO.validIMDbID(externalIDs?.imdbID) ?? TMDBExternalIDsDTO.validIMDbID(base.imdbID),
            posterURL: TMDBClient.imageURL(path: base.posterPath, size: .poster),
            backdropURL: TMDBClient.imageURL(path: base.backdropPath, size: .backdrop),
            plotDeu: plotDeu, plotEng: plotEng,
            genre: base.genreText, year: base.year(mediaType: mediaType),
            rating: base.normalizedRating, voteCount: base.voteCount,
            matchedTitle: base.translatedTitle(language), matchedOriginalTitle: base.displayOriginalTitle,
            hasFullDetails: true, artworkLanguage: language.rawValue
        )
        let (ageRating, region) = ageRating(mediaType: mediaType)
        let rich = TMDBRichDetail(
            cast: cast(), director: director(), writers: writers(),
            runtimeMinutes: runtimeMinutes(mediaType: mediaType),
            ageRating: ageRating, ageRatingRegion: region
        )
        return TMDBFullDetail(details: details, rich: rich)
    }

    /// Die Übersetzung einer Sprache; bei mehreren Ländern die bevorzugte, sonst die erste mit Text.
    private func translation(language: String, preferredCountry: String) -> TMDBTranslationDataDTO? {
        let candidates = (translations?.translations ?? []).filter { $0.languageCode == language }
        let preferred = candidates.first { $0.countryCode == preferredCountry && tmdbNonEmpty($0.data?.overview) != nil }
        return (preferred ?? candidates.first { tmdbNonEmpty($0.data?.overview) != nil })?.data
    }

    private func cast() -> [CastMember] {
        (credits?.cast ?? []).compactMap { entry -> CastMember? in
            guard let name = tmdbNonEmpty(entry.name) else { return nil }
            return CastMember(
                name: name, character: tmdbNonEmpty(entry.character),
                profileURL: TMDBClient.imageURL(path: entry.profilePath, size: .profile)
            )
        }.prefix(TMDBRichDetail.maximumCast).map { $0 }
    }

    private func director() -> String? {
        (credits?.crew ?? []).first { $0.job == "Director" && tmdbNonEmpty($0.name) != nil }.flatMap { tmdbNonEmpty($0.name) }
    }

    /// „Writer" und „Screenplay", entdoppelt in Antwortreihenfolge.
    private func writers() -> [String] {
        var seen = Set<String>()
        return (credits?.crew ?? [])
            .filter { $0.job == "Writer" || $0.job == "Screenplay" }
            .compactMap { tmdbNonEmpty($0.name) }
            .filter { seen.insert($0).inserted }
    }

    /// Film `runtime`, Serie erster `episode_run_time`; 0 heißt „unbekannt".
    private func runtimeMinutes(mediaType: TitleMediaType) -> Int? {
        let value = mediaType == .movie ? runtime : episodeRunTime?.first
        guard let value, value > 0 else { return nil }
        return value
    }

    /// Film: nur die deutsche Einstufung. Serie: deutsch, ersatzweise US (F15, wie 1.1).
    private func ageRating(mediaType: TitleMediaType) -> (String?, String?) {
        switch mediaType {
        case .movie:
            let germany = releaseDates?.results?.first { $0.countryCode == "DE" }
            let certification = germany?.releaseDates?.compactMap { tmdbNonEmpty($0.certification) }.first
            return (certification, certification == nil ? nil : "DE")
        case .tv:
            for region in ["DE", "US"] {
                if let rating = contentRatings?.results?.first(where: { $0.countryCode == region })
                    .flatMap({ tmdbNonEmpty($0.rating) }) {
                    return (rating, region)
                }
            }
            return (nil, nil)
        }
    }
}

// MARK: - Staffel

struct TMDBSeasonEpisodeDTO: Decodable {
    let seasonNumber: Int?
    let episodeNumber: Int?
    let name: String?
    let overview: String?
    let stillPath: String?

    enum CodingKeys: String, CodingKey {
        case name, overview
        case seasonNumber = "season_number"
        case episodeNumber = "episode_number"
        case stillPath = "still_path"
    }
}

struct TMDBSeasonDTO: Decodable {
    let seasonNumber: Int?
    let episodes: [TMDBSeasonEpisodeDTO]?

    enum CodingKeys: String, CodingKey {
        case episodes
        case seasonNumber = "season_number"
    }

    /// Folgen ohne Nummer fallen heraus — ein Text ohne sichere Zuordnung wäre schlimmer als
    /// keiner. Folgen einer anderen Staffel als der angefragten ebenso.
    func episodes(season requested: Int) -> [SeasonEpisodePlot] {
        let season = seasonNumber ?? requested
        guard season == requested else { return [] }
        return (episodes ?? []).compactMap { episode in
            guard let number = episode.episodeNumber, number >= 0,
                  (episode.seasonNumber ?? season) == season else { return nil }
            return SeasonEpisodePlot(
                seasonNumber: season, episodeNumber: number,
                title: tmdbNonEmpty(episode.name), plot: tmdbNonEmpty(episode.overview),
                stillURL: TMDBClient.imageURL(path: episode.stillPath, size: .still)
            )
        }
    }
}

// MARK: - Hilfen

func tmdbNonEmpty(_ text: String?) -> String? {
    guard let trimmed = text?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else { return nil }
    return trimmed
}

private extension Character {
    var isASCIIDigit: Bool { ("0"..."9").contains(self) }
}
