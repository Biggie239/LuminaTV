import Foundation
import Testing
import IPTVSync
@testable import IPTVMetadata

/// Die Wochenlisten von TMDB (B-902 PR 6): Anfragezahl 2 bis höchstens 10, Reihenfolge = Rang,
/// Plakate nur über `TMDBClient.imageURL`, alles oder nichts, Sprache der Liste.
@Suite("TMDBTrendingListLoader")
struct TMDBTrendingListLoaderTests {
    let now = Date(timeIntervalSince1970: 1_792_000_000) // 2026-10-14, UTC
    var utc: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC") ?? .gmt
        return calendar
    }

    /// Ein Eintrag der Wochenliste; Filme tragen `title`/`release_date`, Serien `name`/`first_air_date`.
    func entry(
        _ id: Int, _ name: String, tv: Bool = false, poster: String? = "/p\u{0}.jpg", year: String? = "2026",
        original: String? = nil
    ) -> String {
        let posterJSON = (poster?.replacingOccurrences(of: "\u{0}", with: String(id))).map { "\"\($0)\"" } ?? "null"
        let date = year.map { "\"\($0)-05-01\"" } ?? "null"
        let titleKey = tv ? "name" : "title"
        let originalKey = tv ? "original_name" : "original_title"
        let dateKey = tv ? "first_air_date" : "release_date"
        return """
        {"id":\(id),"\(titleKey)":"\(name)","\(originalKey)":"\(original ?? name)","overview":"Text \(id)",
         "poster_path":\(posterJSON),"backdrop_path":"/b\(id).jpg","\(dateKey)":\(date),
         "vote_average":7.5,"vote_count":120}
        """
    }

    func page(_ entries: [String], totalPages: Int = 1) -> String {
        #"{"page":1,"results":["# + entries.joined(separator: ",") + #"],"total_pages":\#(totalPages)}"#
    }

    /// Router: je Art und Seite eine eigene Antwort; unbekannte Seiten sind leer.
    func router(
        movies: [Int: [String]] = [1: []], series: [Int: [String]] = [1: []], totalPages: Int = 1
    ) -> TMDBRoutedTransport {
        let router = TMDBRoutedTransport()
        for (prefix, pages) in [("/3/trending/movie/week", movies), ("/3/trending/tv/week", series)] {
            router.route(prefix) { url in
                let number = Int(url.tmdbQuery["page"] ?? "") ?? 1
                return TMDBTransport.Response(
                    statusCode: 200, data: Data(self.page(pages[number] ?? [], totalPages: totalPages).utf8)
                )
            }
        }
        return router
    }

    /// Je Art eine gesunde Seite mit einem Eintrag.
    func healthyRouter() -> TMDBRoutedTransport {
        router(movies: [1: [entry(1, "Film")]], series: [1: [entry(2, "Serie", tv: true)]])
    }

    func freshDefaults() throws -> String {
        let name = "TMDBTrendingListLoaderTests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: name))
        defaults.removePersistentDomain(forName: name)
        return name
    }

    /// Jeder Aufruf ohne `defaults` bekommt einen **frischen** Speicher — also ein frisches Budget.
    func loader(
        _ router: TMDBRoutedTransport, recorder: TMDBRejectionRecorder? = nil,
        defaults suiteName: String? = nil, fingerprint: String = "fp-test"
    ) -> TMDBTrendingListLoader {
        TMDBTrendingListLoader(
            makeAccess: { .test(router, recorder: recorder, fingerprint: fingerprint) },
            calendar: utc,
            defaults: UserDefaults(suiteName: suiteName ?? ((try? freshDefaults()) ?? "")) ?? UserDefaults()
        )
    }

    // MARK: - Anfragen

    @Test func fragtJeArtDieErsteSeiteInDerInhaltssprache() async throws {
        let router = healthyRouter()
        _ = await loader(router).fetch(now: now)

        #expect(router.paths == ["/3/trending/movie/week", "/3/trending/tv/week"], "zwei Anfragen, Filme zuerst")
        for url in router.urls {
            #expect(url.tmdbQuery["language"] == "de-DE")
            #expect(url.tmdbQuery["page"] == "1")
            #expect(url.tmdbQuery["api_key"] == tmdbTestKey)
        }
    }

    @Test func mehrSeitenBisZurObergrenzeVonZehnAnfragen() async throws {
        let movies = Dictionary(uniqueKeysWithValues: (1...9).map { number in
            (number, (0..<20).map { entry(number * 100 + $0, "Film \(number * 100 + $0)") })
        })
        let series = Dictionary(uniqueKeysWithValues: (1...9).map { number in
            (number, (0..<20).map { entry(number * 100 + $0, "Serie \(number * 100 + $0)", tv: true) })
        })
        let router = router(movies: movies, series: series, totalPages: 500)
        let snapshot = try #require(await loader(router).fetch(now: now))

        #expect(router.urls.count == 2 * TMDBTrendingListLoader.maxPagesPerKind)
        #expect(router.urls.count == 10)
        #expect(snapshot.movies.count == TMDBTrendingListLoader.entriesPerKind)
        #expect(snapshot.series.count == TMDBTrendingListLoader.entriesPerKind)
        #expect(snapshot.movies.first?.id == 100, "Reihenfolge von TMDB ist der Rang")
        #expect(snapshot.movies.last?.id == 519)
    }

    @Test func hoertAufWennTMDBKeineWeitereSeiteMeldet() async throws {
        let router = router(
            movies: [1: [entry(1, "A")], 2: [entry(2, "B")], 3: [entry(3, "C")]],
            series: [1: [entry(9, "S", tv: true)], 2: [entry(10, "T", tv: true)]],
            totalPages: 2
        )
        let snapshot = try #require(await loader(router).fetch(now: now))

        #expect(router.urls.count == 4, "zwei Seiten je Art")
        #expect(snapshot.movies.map(\.id) == [1, 2])
    }

    /// Der Stempel des Budgets, wie ihn der Lader hinterlassen hat.
    private func stempel(_ suite: String) throws -> TrendingAttemptStamp {
        let ablage = try #require(UserDefaults(suiteName: suite))
        return try #require(TrendingAttemptStamp.read(from: ablage, key: TMDBTrendingListLoader.attemptStampKey))
    }

    /// Filme mit je Seite eigener Antwort **und eigener `total_pages`**; die Serien liefern eine gesunde Seite.
    func routerMitSeitenzahlen(movies: [Int: (entries: [String], totalPages: Int)]) -> TMDBRoutedTransport {
        let router = TMDBRoutedTransport()
        router.route("/3/trending/movie/week") { url in
            let number = Int(url.tmdbQuery["page"] ?? "") ?? 1
            let antwort = movies[number] ?? ([], 1)
            return TMDBTransport.Response(statusCode: 200, data: Data(self.page(antwort.entries, totalPages: antwort.totalPages).utf8))
        }
        router.respond("/3/trending/tv/week", json: page([entry(9, "S", tv: true)]))
        return router
    }

    /// Jede angeforderte, zuvor angekündigte Seite muss Treffer enthalten — auch die letzte.
    /// Ergebnis `nil` und Fehlschlag-Stempel (Der Erhalt der Datei steht im Refresh-Test des Stores.)
    @Test func eineLeereAngeforderteSeiteMachtDenLaufUnvollstaendig() async throws {
        let faelle: [(name: String, movies: [Int: (entries: [String], totalPages: Int)])] = [
            ("angekündigt 50, Seite 2 leer", [1: ([entry(1, "A")], 50), 2: ([], 50)]),
            ("angekündigt 2, letzte Seite leer", [1: ([entry(1, "A")], 2), 2: ([], 2)]),
            ("leere Antwort senkt die Seitenzahl", [1: ([entry(1, "A")], 3), 2: ([], 1)])
        ]
        for fall in faelle {
            let defaults = try freshDefaults()
            let router = routerMitSeitenzahlen(movies: fall.movies)

            let ergebnis = await loader(router, defaults: defaults).fetch(now: now)

            #expect(ergebnis == nil, "\(fall.name): kein Ausschnitt als Ergebnis")
            #expect(router.urls.count == 2, "\(fall.name): Seite 1 und die leere Seite 2; die Serien kommen nicht mehr")
            let gebucht = try stempel(defaults)
            #expect(gebucht.succeeded == false, "\(fall.name): Fehlschlag verbucht")
            #expect(gebucht.successes == 0 && gebucht.runs == 1)
        }
    }

    /// Eine gefüllte letzte Seite bleibt ein Erfolg; spätere Antworten, die `total_pages` ändern, zählen
    /// nicht (die Zahl der ersten Antwort gilt).
    @Test func eineGefuellteLetzteSeiteBleibtEinErfolgUndDieErsteSeitenzahlGilt() async throws {
        let router = routerMitSeitenzahlen(movies: [1: ([entry(1, "A")], 2), 2: ([entry(2, "B")], 9), 3: ([entry(3, "C")], 9)])
        let snapshot = try #require(await loader(router).fetch(now: now))

        #expect(snapshot.movies.map(\.id) == [1, 2], "Seite 2 war die letzte angekündigte")
        #expect(router.urls.count == 3, "zwei Filmseiten und eine Serienseite")
    }

    @Test func dieAnfragezahlJeLaufLiegtImmerZwischenZweiUndZehn() async throws {
        for totalPages in [0, 1, 2, 5, 9, 1_000] {
            let router = router(
                movies: Dictionary(uniqueKeysWithValues: (1...9).map { ($0, [entry($0, "F\($0)")]) }),
                series: Dictionary(uniqueKeysWithValues: (1...9).map { ($0, [entry($0, "S\($0)", tv: true)]) }),
                totalPages: totalPages
            )
            _ = await loader(router).fetch(now: now)
            #expect((2...10).contains(router.urls.count), "total_pages=\(totalPages): \(router.urls.count)")
        }
    }

    // MARK: - Inhalt

    @Test func bautDieEintraegeAusDemTrefferMitLokalemUndOriginalTitel() async throws {
        let router = router(
            movies: [1: [entry(603, "Matrix", original: "The Matrix")]],
            series: [1: [entry(1399, "Spiel der Throne", tv: true, original: "Game of Thrones")]]
        )
        let snapshot = try #require(await loader(router).fetch(now: now))

        let film = try #require(snapshot.movies.first)
        #expect(film.id == 603)
        #expect(film.title == "Matrix")
        #expect(film.originalTitle == "The Matrix")
        #expect(film.year == 2026)
        #expect(film.posterPath == "https://image.tmdb.org/t/p/w500/p603.jpg")
        #expect(film.backdropPath == "https://image.tmdb.org/t/p/w1280/b603.jpg")
        #expect(film.plot == "Text 603")
        #expect(film.rating == "7.5")
        #expect(snapshot.series.first?.title == "Spiel der Throne")
        #expect(snapshot.series.first?.originalTitle == "Game of Thrones")
    }

    /// F7: Eine Wertung gilt erst ab den Mindeststimmen — auch in der Trendliste.
    @Test func eineWertungMitWenigStimmenBleibtLeer() async throws {
        let wenige = entry(1, "Neu").replacingOccurrences(of: "\"vote_count\":120", with: "\"vote_count\":3")
        let genau = entry(2, "Genau").replacingOccurrences(
            of: "\"vote_count\":120", with: "\"vote_count\":\(TMDBCardRules.minimumVoteCount)"
        )
        let router = router(movies: [1: [wenige, genau]], series: [1: [entry(9, "S", tv: true)]])
        let snapshot = try #require(await loader(router).fetch(now: now))

        #expect(snapshot.movies.map(\.rating) == [nil, "7.5"])
    }

    @Test func dieListeTraegtDieSpracheDesZugangsUndGanzeSekunden() async throws {
        let router = healthyRouter()
        let snapshot = try #require(await loader(router).fetch(now: now.addingTimeInterval(0.75)))

        #expect(snapshot.contentLanguage == MetadataContentLanguage.german.rawValue)
        #expect(snapshot.fetchedAt == now, "ganze Sekunden, damit Datei und Speicher gleich sind")
    }

    @Test func eintraegeOhnePlakatOderNamenFallenWegDoppelteAuch() async throws {
        let router = router(
            movies: [1: [
                entry(1, "Gut"),
                entry(2, "OhnePlakat", poster: nil),
                entry(3, "FremderPfad", poster: "/a/b.jpg"),
                entry(4, "  "),
                entry(1, "Doppelt"),
                entry(5, "OhneJahr", year: nil)
            ]],
            series: [1: [entry(9, "S", tv: true)]]
        )
        let snapshot = try #require(await loader(router).fetch(now: now))

        #expect(snapshot.movies.map(\.id) == [1, 5], "ohne Plakat, ohne Namen, mit fremdem Pfad und doppelt fliegt raus")
        #expect(snapshot.movies.first?.title == "Gut", "bei Doppelten gewinnt der erste, also der bessere Rang")
        #expect(snapshot.movies.last?.year == nil, "ein Film ohne Jahr bleibt: die Anbieter-Nummer braucht keines")
    }

    // MARK: - Alles oder nichts

    @Test func scheitertEineSeiteLiefertDerLaufNichtsUndVerbuchtEinenFehlschlag() async throws {
        let defaults = try freshDefaults()
        let router = router(
            movies: [1: [entry(1, "A")], 2: [entry(2, "B")]],
            series: [1: [entry(9, "S", tv: true)]], totalPages: 2
        )
        router.route("/3/trending/tv/week") { _ in TMDBTransport.Response(statusCode: 500, data: Data()) }

        #expect(await loader(router, defaults: defaults).fetch(now: now) == nil)
        let store = try #require(UserDefaults(suiteName: defaults))
        let stamp = try #require(TrendingAttemptStamp.read(from: store, key: TMDBTrendingListLoader.attemptStampKey))
        #expect(stamp.succeeded == false)
        #expect(stamp.at == now)
    }

    @Test func eineLeereArtIstKeinErgebnis() async {
        let router = router(movies: [1: [entry(1, "A")]])

        #expect(await loader(router).fetch(now: now) == nil, "Serien leer: nie eine halbe Liste")
    }

    @Test func einNetzfehlerMittenImLaufLiefertNichts() async {
        let router = healthyRouter()
        router.fail("/3/trending/tv/week", with: URLError(.notConnectedToInternet))

        #expect(await loader(router).fetch(now: now) == nil)
    }
}
