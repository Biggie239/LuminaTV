import Foundation
import IPTVModels

/// Schlanker Client für die TMDB-v3-API in 2.0 (B-902) — URL-Bau und Decoding, I/O über den
/// injizierbaren `TMDBTransport`. Abgeleitet aus dem 1.1-Client (`11cb50c8~1`), angepasst an die
/// heutigen Verträge. **Nicht verdrahtet** bis PR 4a.
///
/// **Die Endpunkte sind bewusst nicht öffentlich**: Jeder Abruf muss durch
/// `TMDBAccess.perform` gehen, der den gemeinsamen Deckel hält, 429-Pausen setzt und 401 meldet.
/// Öffentlich bleiben nur die Bildadressen.
///
/// **ADR 0002 — der Schlüssel steckt im Query-String** (`api_key`, v3-Schlüssel wie 1.1). Er darf
/// in keinem Fehler, keinem Log und keiner Beschreibung auftauchen: Alle Fehler sind `TMDBError`
/// (nur Codes), dieser Typ hat keinen Logger, und `description` verdeckt den Schlüssel.
public struct TMDBClient: Sendable {
    private let apiKey: String
    private let transport: TMDBTransport
    private let language: MetadataContentLanguage

    static let apiHost = "api.themoviedb.org"
    /// Einziger zulässiger Bild-Host. Öffentlich für die Positivliste der Apple-TV-Bühne (I3).
    public static let imageHost = "image.tmdb.org"

    init(apiKey: String, transport: TMDBTransport = .live, language: MetadataContentLanguage = .current) {
        self.apiKey = apiKey
        self.transport = transport
        self.language = language
    }

    // MARK: - Endpunkte

    /// `GET /3/movie|tv/{id}` — Kurzabruf für die Kachel mit Anbieter-Kennung: Poster, Szenenbild,
    /// Jahr, Wertung, Text in der Inhaltssprache. Eine Teil-Zeile (`hasFullDetails == false`).
    func details(id: Int, mediaType: TitleMediaType) async throws -> TMDBTitleDetails {
        guard id > 0 else { throw TMDBError.badResponse }
        let data = try await fetch(path: "/3/\(mediaType.tmdbPathSegment)/\(id)")
        let dto: TMDBTitleDTO = try decode(data)
        return dto.partialDetails(mediaType: mediaType, language: language)
    }

    /// `GET /3/movie|tv/{id}?append_to_response=credits,release_dates|content_ratings,external_ids,translations`
    /// — **ein** Abruf für die Detailseite: Werkzeile mit beiden Texten und IMDb-Nummer plus
    /// Besetzung, Regie, Drehbuch, Laufzeit und Altersfreigabe.
    func fullDetails(id: Int, mediaType: TitleMediaType) async throws -> TMDBFullDetail {
        guard id > 0 else { throw TMDBError.badResponse }
        let ratings = mediaType == .movie ? "release_dates" : "content_ratings"
        let data = try await fetch(
            path: "/3/\(mediaType.tmdbPathSegment)/\(id)",
            queryItems: [URLQueryItem(name: "append_to_response", value: "credits,\(ratings),external_ids,translations")]
        )
        let dto: TMDBFullDetailDTO = try decode(data)
        return dto.fullDetail(mediaType: mediaType, language: language)
    }

    /// `GET /3/search/movie|tv?query=&year=|first_air_date_year=` — erste Ergebnisseite, in der
    /// Reihenfolge von TMDB. Die Auswahl trifft `TitleMatch`, nicht dieser Typ.
    ///
    /// `language` (B-923) ersetzt **nur für diesen Aufruf** die Sprache des Clients — die
    /// Zweitsuche in der Präfixsprache. Alle anderen Abrufe behalten die Client-Sprache.
    func search(
        title: String, mediaType: TitleMediaType, year: Int?, language searchLanguage: TMDBSearchLanguage? = nil
    ) async throws -> [TMDBSearchHit] {
        var items = [URLQueryItem(name: "query", value: title)]
        if let year {
            items.append(URLQueryItem(name: mediaType == .movie ? "year" : "first_air_date_year", value: String(year)))
        }
        let data: Data
        do {
            data = try await fetch(
                path: "/3/search/\(mediaType.tmdbPathSegment)", queryItems: items, languageOverride: searchLanguage?.code
            )
        } catch TMDBError.notFound {
            // Ein 404 (oder Statuscode 34) des **Suchendpunkts** sagt nichts über ein Werk: Der Dienst
            // ist gestört, kein Titel wurde als fehlend bestätigt. Als `notFound` würde er als Werk-
            // Fehltreffer gemerkt bzw. als tote Nummer gelesen (B-923).
            throw TMDBError.badResponse
        }
        let response: TMDBResultsDTO = try decode(data)
        return response.results.map { $0.searchHit(mediaType: mediaType) }
    }

    /// `GET /3/tv/{id}/season/{n}` — alle Folgen **einer** Staffel in der Sprache dieses Clients.
    /// Eine Staffel, die TMDB nicht kennt, ist `notFound` (Anbieter zählen oft anders).
    func season(tvID: Int, season: Int) async throws -> [SeasonEpisodePlot] {
        guard tvID > 0, season >= 0 else { throw TMDBError.badResponse }
        let data = try await fetch(path: "/3/tv/\(tvID)/season/\(season)")
        let dto: TMDBSeasonDTO = try decode(data)
        return dto.episodes(season: season)
    }

    /// `GET /3/trending/movie|tv/week?page=` — eine Seite der Wochenliste (20 Treffer, Rang = Antwort-
    /// reihenfolge) in der Sprache dieses Clients. Die Auswahl der Seiten trifft `TMDBTrendingListLoader`.
    func trending(mediaType: TitleMediaType, page: Int) async throws -> TMDBTrendingPage {
        guard page >= 1 else { throw TMDBError.badResponse }
        let data = try await fetch(
            path: "/3/trending/\(mediaType.tmdbPathSegment)/week",
            queryItems: [URLQueryItem(name: "page", value: String(page))]
        )
        let dto: TMDBTrendingPageDTO = try decode(data)
        return TMDBTrendingPage(
            hits: dto.results.map { $0.searchHit(mediaType: mediaType) }, totalPages: dto.totalPages ?? 1
        )
    }

    // MARK: - Bildadressen

    /// Bildgrößen. Poster `w500`, Szenenbild `w1280`, Personen `w185`, Standbild `w300`.
    public enum ImageSize: String, Sendable {
        case poster = "w500"
        case backdrop = "w1280"
        case profile = "w185"
        case still = "w300"
    }

    /// **Die einzige Stelle, die eine TMDB-Bildadresse bildet.** Angenommen wird nur ein
    /// Bildpfad der Form `/name.ext` — kein Host, kein `//`, keine Query, kein Fragment, keine
    /// Verzeichnisse. Alles andere ist `nil`; so kann eine Antwort nie einen fremden Host in die
    /// Anzeige oder die Apple-TV-Bühne schmuggeln.
    public static func imageURL(path: String?, size: ImageSize) -> String? {
        guard let path, path.hasPrefix("/"), path.count > 1 else { return nil }
        let name = path.dropFirst()
        guard !name.contains("/"),
              name.unicodeScalars.allSatisfy({ allowedPathScalars.contains($0) })
        else { return nil }
        var components = URLComponents()
        components.scheme = "https"
        components.host = imageHost
        components.path = "/t/p/\(size.rawValue)\(path)"
        return components.string
    }

    private static let allowedPathScalars = CharacterSet(
        charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789._-"
    )

    // MARK: - Intern

    private func fetch(path: String, queryItems: [URLQueryItem] = [], languageOverride: String? = nil) async throws -> Data {
        let url = try requestURL(path: path, queryItems: queryItems, languageOverride: languageOverride)
        let response: TMDBTransport.Response
        do {
            response = try await transport.send(url)
        } catch let error as TMDBError {
            throw error
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            // B-612: Ein `URLError(.cancelled)` aus einem abgebrochenen Task ist kein Netzfehler.
            if Task.isCancelled { throw CancellationError() }
            // Nur der bereinigte Code — der rohe Fehler trägt die Adresse samt Schlüssel.
            throw TMDBError.network((error as? URLError)?.code)
        }
        return try Self.payload(of: response)
    }

    private func requestURL(path: String, queryItems: [URLQueryItem], languageOverride: String? = nil) throws -> URL {
        var components = URLComponents()
        components.scheme = "https"
        components.host = Self.apiHost
        components.path = path
        components.queryItems = [
            URLQueryItem(name: "api_key", value: apiKey),
            URLQueryItem(name: "language", value: languageOverride ?? language.rawValue),
        ] + queryItems
        // `URLComponents` lässt `+` unkodiert; der Server läse es als Leerzeichen („C++" → „C  ").
        components.percentEncodedQuery = components.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
        guard let url = components.url else { throw TMDBError.badResponse }
        return url
    }

    /// Der einzige Übergang Status → Fehler.
    private static func payload(of response: TMDBTransport.Response) throws -> Data {
        switch response.statusCode {
        case 200...299:
            // TMDB meldet manche Fehler auch mit 200 im Fehler-Envelope (`success: false`).
            if let envelope = statusEnvelope(response.data) { throw error(forStatusCode: envelope) }
            return response.data
        case 401: throw TMDBError.unauthorized
        case 404: throw TMDBError.notFound
        case 429: throw TMDBError.throttled(retryAfter: response.retryAfter)
        default:
            if let envelope = statusEnvelope(response.data) { throw error(forStatusCode: envelope) }
            throw TMDBError.badResponse
        }
    }

    /// `status_code` eines Fehler-Envelopes (`{"status_code":…,"success":false}`), sonst `nil`.
    private static func statusEnvelope(_ data: Data) -> Int? {
        guard let envelope = try? JSONDecoder().decode(TMDBStatusEnvelope.self, from: data),
              envelope.success == false else { return nil }
        return envelope.statusCode ?? 0
    }

    /// `3`, `7`, `10`: Schlüssel zurückgewiesen. `34`: nicht gefunden. `25`: Drosselung.
    static func error(forStatusCode statusCode: Int) -> TMDBError {
        switch statusCode {
        case 3, 7, 10: .unauthorized
        case 34: .notFound
        case 25: .throttled(retryAfter: nil)
        default: .badResponse
        }
    }

    private func decode<Value: Decodable>(_ data: Data) throws -> Value {
        do {
            return try JSONDecoder().decode(Value.self, from: data)
        } catch {
            throw TMDBError.badResponse
        }
    }
}

extension TMDBClient: CustomStringConvertible, CustomDebugStringConvertible, CustomReflectable {
    public var description: String { "TMDBClient(<verdeckt>, language: \(language.rawValue))" }
    public var debugDescription: String { description }
    public var customMirror: Mirror { Mirror(self, children: ["language": language.rawValue], displayStyle: .struct) }
}
