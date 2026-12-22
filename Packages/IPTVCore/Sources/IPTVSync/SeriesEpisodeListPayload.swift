import Foundation
import IPTVProviders

/// Die Nutzlast von `CachedSeriesEpisodeList` (B-823): eine **Positivliste**.
///
/// Gespeichert wird nur, was die Folgenliste anzeigt. Bewusst nicht dabei: Zugangsdaten, Panel-
/// und Stream-Adressen (`direct_source` wird nicht einmal dekodiert), Staffel-Blöcke und das
/// Serien-Cover. Eigene Typen statt `XtreamSeriesInfo` zu kodieren, damit ein später im Panel-
/// Modell ergänztes Feld nicht stillschweigend auf der Platte landet — ein neues Feld hier ist
/// eine bewusste Entscheidung (Positivlisten-Test).
///
/// **Bild-Adressen** werden über `URLComponents` geprüft und mit Nutzerinfo (`user:pass@`)
/// verworfen; eine nicht lesbare Adresse fällt ebenfalls weg.
public struct SeriesEpisodeListPayload: Codable, Sendable, Equatable {
    public struct Series: Codable, Sendable, Equatable {
        public var name: String?
        public var plot: String?
        public var cast: String?
        public var genre: String?
        public var providerTMDBID: Int?
        /// B-840: Wertung (roh, wie vom Panel; normalisiert wird beim Anzeigen) und
        /// Erscheinungsjahr. Optional und additiv — ältere gespeicherte Listen ohne die Schlüssel
        /// dekodieren weiter (`nil`).
        public var rating: String?
        public var releaseYear: Int?
        /// B-889: das ausgewählte Anbieter-Querbild (`backdrop_path`), damit die Serienseite es
        /// auch offline zeigt. Nur eine Adresse, geprüft wie die Folgenbilder (`safeImageURL`).
        /// Optional und additiv — ältere gespeicherte Listen dekodieren weiter (`nil`).
        public var backdropURL: String?
    }

    public struct Episode: Codable, Sendable, Equatable {
        public var id: Int?
        public var episodeNum: Int?
        public var season: Int?
        public var title: String?
        public var containerExtension: String?
        public var imageURL: String?
        public var plot: String?
        public var durationSeconds: Int?
        public var durationText: String?
    }

    public struct Season: Codable, Sendable, Equatable {
        public var number: Int
        public var episodes: [Episode]
    }

    public var series: Series?
    public var seasons: [Season]

    public init(_ info: XtreamSeriesInfo) {
        series = info.info.map {
            Series(
                name: $0.name, plot: $0.plot, cast: $0.cast, genre: $0.genre,
                providerTMDBID: $0.tmdbID, rating: $0.rating, releaseYear: $0.releaseYear,
                backdropURL: Self.safeImageURL($0.backdropURL)
            )
        }
        seasons = info.episodesBySeasonNumber.keys.sorted().map { number in
            Season(
                number: number,
                episodes: (info.episodesBySeasonNumber[number] ?? []).map { episode in
                    Episode(
                        id: episode.id, episodeNum: episode.episodeNum, season: episode.season,
                        title: episode.title, containerExtension: episode.containerExtension,
                        imageURL: Self.safeImageURL(episode.info?.image),
                        plot: episode.info?.plot, durationSeconds: episode.info?.durationSeconds,
                        durationText: episode.info?.duration
                    )
                }
            )
        }
    }

    /// Wieder die Form, die die Folgenliste liest. Staffel-Block und Serien-Cover bleiben leer;
    /// das Querbild kommt als einzelne Adresse zurück (B-889).
    public func makeInfo() -> XtreamSeriesInfo {
        var bySeason: [Int: [XtreamEpisode]] = [:]
        for season in seasons {
            bySeason[season.number] = season.episodes.map { episode in
                let hasInfo = episode.imageURL != nil || episode.plot != nil
                    || episode.durationSeconds != nil || episode.durationText != nil
                return XtreamEpisode(
                    id: episode.id, episodeNum: episode.episodeNum, title: episode.title,
                    containerExtension: episode.containerExtension, season: episode.season,
                    info: hasInfo
                        ? XtreamEpisodeInfo(
                            image: episode.imageURL, plot: episode.plot,
                            durationSeconds: episode.durationSeconds, duration: episode.durationText
                        )
                        : nil
                )
            }
        }
        return XtreamSeriesInfo(
            info: series.map {
                XtreamSeriesDetail(
                    name: $0.name, cover: nil, plot: $0.plot, cast: $0.cast, genre: $0.genre,
                    categoryID: nil, tmdbID: $0.providerTMDBID, rating: $0.rating,
                    releaseDate: $0.releaseYear.map { String($0) },
                    backdropPath: $0.backdropURL.map { [$0] } ?? []
                )
            },
            seasons: nil,
            episodesBySeasonNumber: bySeason
        )
    }

    /// `nil` für alles, was Zugangsdaten tragen könnte oder keine gewöhnliche Bild-Adresse ist.
    /// **Im Zweifel weglassen:** Ein fehlendes Folgenbild kostet nur das Bild; eine Adresse mit
    /// Zugangsdaten auf der Platte wäre ein Datenschutzfehler. Die Zugangsdaten der Quelle sind an
    /// dieser Stelle nicht verfügbar, deshalb eine Negativliste typischer Formen:
    /// - nur `http`/`https` mit Host, keine Nutzerinfo (`user:pass@`);
    /// - Query-Schlüssel wie `username`, `password`, `token` …;
    /// - Xtream-Stream-Pfade der Form `/series|movie|live/<benutzer>/<passwort>/<nummer>[.endung]`
    ///   — bewusst nur genau diese Form am Pfadanfang: Bilddienste führen `series`/`movie` als
    ///   gewöhnliche Verzeichnisse (TheTVDB `/banners/v4/series/…`, `/images/series/…`), und die
    ///   dürfen nicht wegfallen;
    /// - Datei-Endungen von Videocontainern (`mkv`, `mp4`, `ts`, `m3u8` …).
    static func safeImageURL(_ raw: String?) -> String? {
        guard let raw = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty,
              let components = URLComponents(string: raw),
              let scheme = components.scheme?.lowercased(), ["http", "https"].contains(scheme),
              let host = components.host, !host.isEmpty,
              components.user == nil, components.password == nil
        else { return nil }
        for item in components.queryItems ?? []
        where forbiddenQueryNames.contains(item.name.lowercased()) {
            return nil
        }
        let segments = components.path.split(separator: "/").map { $0.lowercased() }
        if isXtreamStreamPath(segments) { return nil }
        if let last = segments.last, let dot = last.lastIndex(of: "."),
           videoExtensions.contains(String(last[last.index(after: dot)...])) {
            return nil
        }
        return raw
    }

    private static let forbiddenQueryNames: Set<String> = [
        "username", "user", "password", "pass", "pwd", "token", "key", "apikey", "api_key",
        "secret", "auth", "access_token"
    ]
    private static let streamPathMarkers: Set<String> = ["series", "movie", "live"]

    /// Genau `/<marker>/<benutzer>/<passwort>/<nummer>[.endung]`: Marker als erstes Segment, drei
    /// Folgesegmente, das letzte ohne Endung rein numerisch — so baut Xtream Abspiel-Adressen.
    private static func isXtreamStreamPath(_ segments: [String]) -> Bool {
        guard segments.count == 4, let first = segments.first, streamPathMarkers.contains(first),
              let last = segments.last
        else { return false }
        let stem = last.split(separator: ".", maxSplits: 1).first.map(String.init) ?? last
        return !stem.isEmpty && stem.allSatisfy(\.isNumber)
    }
    private static let videoExtensions: Set<String> = [
        "mkv", "mp4", "ts", "m3u8", "m3u", "avi", "mov", "m4v", "flv", "wmv", "webm", "mpg", "mpeg"
    ]
}
