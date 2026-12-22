import Foundation
import IPTVMetadata
import IPTVModels
import IPTVSync
import SwiftData

/// Gemeinsame TMDB-Attrappe der gehosteten Tests (B-902 PR 4a) — Nachfolgerin von `TVDBHostedFake` für
/// alle Wege, die der Kartenlader bedient (Karten, Weiterschauen, Bühnen-Poster, Katalog-Kopf).
///
/// Sie antwortet auf genau die Pfade, die `TMDBLookup` anfragt (`/3/search/movie|tv`, `/3/movie|tv/{id}`) sowie —
/// seit B-902 PR 5c — auf die Staffel einer Serie (`/3/tv/{id}/season/{n}`, Texte je Sprache) und **zählt
/// jede Anfrage mit** — die Zusagen „Cache zuerst" und „genau ein Abruf je Kachel" sind sonst
/// nur behauptet. Ein Pfad ohne Antwort endet als 404, nie als stiller Erfolg.
///
/// **Die Nummer eines Titels ist seine TMDB-Nummer — und damit die Anbieter-Kennung**, unter der die
/// Katalogzeile ihn direkt abruft. Die Adressen der Bilder haben die Form, die `TMDBClient.imageURL`
/// durchlässt (`https://image.tmdb.org/t/p/w500/<Datei>` beziehungsweise `…/w1280/<Datei>`); der Dateiname
/// steckt in `Title.file`, damit Tests wie bisher am Dateinamen erkennen, welcher Treffer ankam.
final class TMDBHostedFake: @unchecked Sendable {
    /// Besetzung, Regie, Drehbuch, Laufzeit, FSK und IMDb-Nummer eines Titels (Anhänge des Detailabrufs).
    struct Rich: Sendable {
        var runtime = 136
        var cast = ["Alice Darsteller", "Bob Darsteller"]
        var director = "Dora Regie"
        var writer = "Willi Buch"
        var certification = "16"
        var imdbID = "tt0133093"
    }

    /// Eine Folge in einer Staffelantwort. Ohne `…EN` gilt der deutsche Text in jeder Sprache; ein `nil` im
    /// Deutschen heißt „TMDB hat dafür keine deutsche Übersetzung" (leerer Text beziehungsweise fehlender Name).
    struct Episode: Sendable {
        let number: Int
        var nameDE: String?
        var overviewDE: String?
        var nameEN: String?
        var overviewEN: String?

        init(_ number: Int, nameDE: String? = nil, overviewDE: String? = nil, nameEN: String? = nil, overviewEN: String? = nil) {
            self.number = number
            self.nameDE = nameDE
            self.overviewDE = overviewDE
            self.nameEN = nameEN
            self.overviewEN = overviewEN
        }

        fileprivate func json(season: Int, english: Bool) -> String {
            let name = english ? nameEN : nameDE
            let overview = english ? overviewEN : overviewDE
            var fields = [#""episode_number":\#(number)"#, #""season_number":\#(season)"#, #""still_path":"/e\#(number).jpg""#]
            if let name { fields.append(#""name":"\#(name)""#) }
            fields.append(#""overview":"\#(overview ?? "")""#)
            return "{" + fields.joined(separator: ",") + "}"
        }
    }

    struct Title: Sendable {
        let id: Int
        let name: String
        var file: String
        var type: TitleMediaType = .movie
        var year = 1999
        /// Ob Suchtreffer und Abruf ein Szenenbild tragen.
        var hasBackdrop = true
        /// Ob Suchtreffer und Abruf ein Plakat tragen — ohne entsteht ein reiner Wertungstreffer.
        var hasPoster = true
        /// `vote_average` und `vote_count`; 0 Stimmen heißt „noch nicht bewertet".
        var rating = 7.4
        var votes = 500
        /// B-902 PR 5a: Sprachabhängiges. Ohne `englishName` gilt `name` in jeder Sprache; ohne `genre`
        /// trägt die Antwort kein Genre (wie bisher).
        var englishName: String?
        var genreDE: String?
        var genreEN: String?
        var overviewDE = "Text"
        var overviewEN: String?
        /// Was der Detailabruf (`append_to_response`) an Anhängen liefert; `nil` = keine Anhänge.
        var rich: Rich? = Rich()
        /// Nur Serien: die Folgen je Staffelnummer mit Texten je Sprache. Eine Staffel ohne Eintrag antwortet 404.
        var seasons: [Int: [Episode]] = [:]

        init(
            _ id: Int, _ name: String, file: String? = nil, type: TitleMediaType = .movie, year: Int = 1999,
            hasBackdrop: Bool = true, hasPoster: Bool = true, rating: Double = 7.4, votes: Int = 500
        ) {
            self.id = id
            self.name = name
            self.file = file ?? "\(id).jpg"
            self.type = type
            self.year = year
            self.hasBackdrop = hasBackdrop
            self.hasPoster = hasPoster
            self.rating = rating
            self.votes = votes
        }

        var posterURL: String { "https://image.tmdb.org/t/p/w500/\(file)" }
        var backdropURL: String { "https://image.tmdb.org/t/p/w1280/\(file)" }
        fileprivate var segment: String { type == .tv ? "tv" : "movie" }

        /// Die Staffelantwort in der Abrufsprache; `nil`, wenn die Staffel unbekannt ist (404).
        fileprivate func seasonJSON(_ number: Int, language: String?) -> String? {
            guard let episodes = seasons[number] else { return nil }
            let english = language == "en-US"
            return #"{"season_number":\#(number),"episodes":["#
                + episodes.map { $0.json(season: number, english: english) }.joined(separator: ",") + "]}"
        }

        /// Die Antwort in der Abrufsprache (`de-DE` oder `en-US`); `detail` hängt die Anhänge des
        /// Detailabrufs an.
        fileprivate func json(language: String?, detail: Bool = false) -> String {
            let english = language == "en-US"
            let nameKey = type == .tv ? "name" : "title"
            let dateKey = type == .tv ? "first_air_date" : "release_date"
            let shownName = english ? (englishName ?? name) : name
            let overview = english ? (overviewEN ?? overviewDE) : overviewDE
            let backdrop = hasBackdrop ? #""backdrop_path":"/\#(file)","# : ""
            let poster = hasPoster ? #""poster_path":"/\#(file)","# : ""
            let genre = (english ? genreEN : genreDE).map { #""genres":[{"name":"\#($0)"}],"# } ?? ""
            var result = #"{"id":\#(id),"\#(nameKey)":"\#(shownName)","overview":"\#(overview)","#
                + poster + backdrop + genre
                + #""\#(dateKey)":"\#(year)-03-30","vote_average":\#(rating),"vote_count":\#(votes)"#
            if detail, let rich { result += "," + richFragment(rich) }
            return result + "}"
        }

        private func richFragment(_ rich: Rich) -> String {
            let cast = rich.cast.map { #"{"name":"\#($0)","character":"Rolle","profile_path":"/p.jpg"}"# }.joined(separator: ",")
            let crew = #"{"name":"\#(rich.director)","job":"Director"},{"name":"\#(rich.writer)","job":"Writer"}"#
            let ratings = type == .tv
                ? #""content_ratings":{"results":[{"iso_3166_1":"DE","rating":"\#(rich.certification)"}]}"#
                : #""release_dates":{"results":[{"iso_3166_1":"DE","release_dates":[{"certification":"\#(rich.certification)"}]}]}"#
            var translations = [#"{"iso_639_1":"de","iso_3166_1":"DE","data":{"overview":"\#(overviewDE)"}}"#]
            if let overviewEN {
                translations.append(#"{"iso_639_1":"en","iso_3166_1":"US","data":{"overview":"\#(overviewEN)"}}"#)
            }
            // Serien tragen die Laufzeit als `episode_run_time`, Filme als `runtime`.
            let runtime = type == .tv ? #""episode_run_time":[\#(rich.runtime)]"# : #""runtime":\#(rich.runtime)"#
            return runtime + #","credits":{"cast":[\#(cast)],"crew":[\#(crew)]},"#
                + ratings + #","external_ids":{"imdb_id":"\#(rich.imdbID)"},"#
                + #""translations":{"translations":[\#(translations.joined(separator: ","))]}"#
        }
    }

    private let lock = NSLock()
    private var titles: [Title]
    private var seen: [String] = []
    private var detailFetches: [String] = []
    private var seasonLanguages: [String] = []
    private var queries: [String] = []
    private var failure: Int?
    private var catchAllFile: String?
    private var nextCatchAllID = 10_000
    private var hook: (@Sendable (String) async -> Void)?

    init(_ titles: Title...) { self.titles = titles }

    /// Eine Attrappe, die **jeden** gesuchten Titel kennt (eigene Nummer, Plakatdatei `file`) — für
    /// Tests, die viele verschiedene Kanäle durchlaufen lassen, ohne jeden einzeln anzulegen.
    init(answeringEveryTitleWith file: String) {
        titles = []
        catchAllFile = file
    }

    func add(_ title: Title) { lock.withLock { titles.append(title) } }

    /// Antwortet auf **jede** Anfrage mit diesem HTTP-Status (z. B. 401) statt mit Daten.
    func fail(withStatus status: Int?) { lock.withLock { failure = status } }

    /// Läuft nach dem Mitzählen jeder Anfrage und vor ihrer Antwort — für Tests, die Antworten
    /// zurückhalten (Abbruch vor der Antwort).
    func onRequest(_ hook: @escaping @Sendable (String) async -> Void) { lock.withLock { self.hook = hook } }

    /// Die Suchbegriffe aller `search`-Anfragen, in der Reihenfolge des Eintreffens.
    var searchQueries: [String] { lock.withLock { queries } }

    /// Pfade aller Anfragen, in der Reihenfolge des Eintreffens.
    var paths: [String] { lock.withLock { seen } }
    var requestCount: Int { paths.count }

    func count(prefix: String) -> Int { paths.filter { $0.hasPrefix(prefix) }.count }

    /// Pfade der **Detailabrufe** (`append_to_response`), getrennt von den Kurzabrufen derselben Adresse.
    var detailPaths: [String] { lock.withLock { detailFetches } }

    /// Die Abrufsprachen aller **Staffelabrufe**, in der Reihenfolge des Eintreffens (`de-DE`, `en-US`).
    var seasonFetchLanguages: [String] { lock.withLock { seasonLanguages } }
    /// Pfade aller Staffelabrufe.
    var seasonPaths: [String] { paths.filter { $0.contains("/season/") } }

    // MARK: - Zugang

    /// Ein eigener Deckel je Zugang ohne Mindestabstand: Der gemeinsame Deckel der App (50 ms Abstand)
    /// ließe die Tests auf Zeit warten, die sie nicht prüfen.
    var access: TMDBAccess {
        TMDBAccess(
            key: ResolvedTMDBKey(apiKey: "hosted-test-key", fingerprint: "hosted-fp"),
            transport: transport,
            gate: TMDBRequestGate(maxConcurrent: 6, minimumSpacing: .zero, defaultThrottlePause: .milliseconds(10))
        )
    }

    /// Ein Lader gegen diese Attrappe. `store` ist optional, damit Tests den Bestand vorab füllen
    /// können.
    func makeLoader(
        container: ModelContainer, store: TMDBTitleStore? = nil, maxConcurrentLookups: Int = 6
    ) -> CardArtworkLoader {
        CardArtworkLoader(
            store: store ?? TMDBTitleStore.make(modelContainer: container),
            makeAccess: { [self] in access },
            maxConcurrentLookups: maxConcurrentLookups
        )
    }

    var transport: TMDBTransport {
        TMDBTransport { [self] url in
            let (status, body) = respond(path: url.path, query: url.query)
            if let hook = lock.withLock({ hook }) { await hook(url.path) }
            return TMDBTransport.Response(statusCode: status, data: Data(body.utf8))
        }
    }

    // MARK: - Antworten

    private func respond(path: String, query: String?) -> (Int, String) {
        let known: [Title]
        let forced: Int?
        lock.lock()
        seen.append(path)
        known = titles
        forced = failure
        lock.unlock()
        if let forced { return (forced, #"{"status_code":7,"success":false}"#) }

        for type in [TitleMediaType.movie, .tv] where path == "/3/search/\(type == .tv ? "tv" : "movie")" {
            lock.withLock { queries.append(query?.queryValue("query") ?? "") }
            let wanted = query?.queryValue("query")?.lowercased()
            var candidates = known.filter { $0.type == type && $0.name.lowercased() == wanted }
            if candidates.isEmpty, let original = query?.queryValue("query"), !original.isEmpty,
               let invented = inventTitle(named: original, type: type) {
                candidates = [invented]
            }
            let language = query?.queryValue("language")
            return (200, #"{"results":[\#(candidates.map { $0.json(language: language) }.joined(separator: ","))]}"#)
        }
        if let season = seasonRequest(path: path, in: known) {
            let language = query?.queryValue("language")
            guard let body = season.title.seasonJSON(season.number, language: language) else {
                return (404, #"{"status_code":34,"success":false}"#)
            }
            lock.withLock { seasonLanguages.append(language ?? "") }
            return (200, body)
        }
        for title in known where path == "/3/\(title.segment)/\(title.id)" {
            let isDetail = query?.queryValue("append_to_response") != nil
            if isDetail { lock.withLock { detailFetches.append(path) } }
            return (200, title.json(language: query?.queryValue("language"), detail: isDetail))
        }
        return (404, #"{"status_code":34,"success":false}"#)
    }

    /// `/3/tv/{id}/season/{n}` einer bekannten Serie.
    private func seasonRequest(path: String, in known: [Title]) -> (title: Title, number: Int)? {
        let parts = path.split(separator: "/")
        guard parts.count == 5, parts[0] == "3", parts[1] == "tv", parts[3] == "season",
              let id = Int(parts[2]), let number = Int(parts[4]),
              let title = known.first(where: { $0.type == .tv && $0.id == id }) else { return nil }
        return (title, number)
    }

    /// Nur mit `answeringEveryTitleWith`: legt zum gesuchten Namen einen Titel an.
    private func inventTitle(named name: String, type: TitleMediaType) -> Title? {
        lock.withLock {
            guard let file = catchAllFile else { return nil }
            let title = Title(nextCatchAllID, name, file: file, type: type)
            nextCatchAllID += 1
            titles.append(title)
            return title
        }
    }
}

private extension String {
    /// Wert eines Query-Parameters aus einer rohen Query-Zeichenkette.
    func queryValue(_ name: String) -> String? {
        URLComponents(string: "?" + self)?.queryItems?.first(where: { $0.name == name })?.value
    }
}
