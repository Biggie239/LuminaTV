import Foundation
import SwiftData
import Testing
import IPTVModels
@testable import IPTVMetadata

/// Die Fassade der Detailseite (B-902 PR 5a): Anfragezahlen, Sprachwechsel, überholte Abrufe,
/// 401 und Abbruch. Jeder Zähltest nennt seine Voraussetzungen im Kommentar — „1 / 2 / 3" gilt für
/// eine **erfolgreiche kalte** Auflösung, eine erfolglose Suche kann früher enden, und „0 warm" setzt
/// eine gültige Werkzeile **und** gültige reiche Angaben im Speicher voraus.
@Suite struct TMDBEnrichmentTests {
    private typealias Fixture = TMDBStoreFixture

    private let moviePath = "/3/movie/603"
    private let searchPath = "/3/search/movie"

    // MARK: - Bausteine

    private func fullData(runtime: Int? = nil) throws -> Data {
        try tmdbFixtureObject("tmdb2-movie-full") { object in
            if let runtime { object["runtime"] = runtime }
        }
    }

    /// Router für **einen** Film: Suche (Treffer 603) und Volldetail unter seiner Nummer.
    private func matrixRouter() throws -> TMDBRoutedTransport {
        let router = TMDBRoutedTransport()
        router.respond(searchPath, json: TMDBLoaderBed.search(TMDBLoaderBed.searchHit(603, "The Matrix")))
        router.respond(moviePath, data: try fullData())
        return router
    }

    private func matrix(id: Int? = nil) throws -> EnrichmentIdentity {
        try Fixture.identity("The Matrix", .movie, id: id)
    }

    private var nameKey: String {
        TitleSearchKey.make(title: "The Matrix", mediaType: .movie, year: nil) ?? ""
    }

    private var storedRich: TMDBRichDetail {
        TMDBRichDetail(cast: [], director: "Gespeichert", writers: [], runtimeMinutes: 100, ageRating: "12", ageRatingRegion: "DE")
    }

    private func detail(
        _ identity: EnrichmentIdentity,
        router: TMDBRoutedTransport,
        store: TMDBTitleStore,
        language: MetadataContentLanguage = .german,
        recorder: TMDBRejectionRecorder? = nil,
        sourceID: UUID? = nil,
        onRejected: (@Sendable (EnrichmentIdentity.ProviderKey) async -> Void)? = nil,
        now: Date = Date()
    ) async throws -> TMDBEnrichment.Detail? {
        try await TMDBEnrichment.detail(
            for: identity, sourceID: sourceID, store: store, language: language,
            makeAccess: { .test(router, recorder: recorder, language: language) },
            onRejectedProviderKey: onRejected, now: now
        )
    }

    // MARK: - Kalt: 1 / 2 / 3

    /// Voraussetzungen: leerer Speicher, Anbieter-Kennung 603 gültig, Abruf erfolgreich.
    @Test func coldWithAProviderIDCostsOneRequest() async throws {
        let router = try matrixRouter()
        let (store, _) = try Fixture.makeStore()

        let result = try #require(try await detail(try matrix(id: 603), router: router, store: store))

        #expect(router.paths == [moviePath])
        #expect(result.match.details.tmdbID == 603)
        #expect(result.match.quality == .trusted)
        #expect(result.rich != nil)
        #expect(result.isComplete)
    }

    /// Voraussetzungen: leerer Speicher, keine Kennung, Suche trifft genau 603, Abruf erfolgreich.
    @Test func coldWithoutAProviderIDCostsTwoRequests() async throws {
        let router = try matrixRouter()
        let (store, _) = try Fixture.makeStore()

        let result = try #require(try await detail(try matrix(), router: router, store: store))

        #expect(router.paths == [searchPath, moviePath])
        #expect(result.rich != nil && result.isComplete)
    }

    /// Voraussetzungen: leerer Speicher, Kennung 999 → 404, Suche trifft 603, Abruf erfolgreich.
    @Test func coldWithARejectedProviderIDCostsThreeRequests() async throws {
        let router = try matrixRouter()
        router.respond("/3/movie/999", status: 404, json: #"{"status_code":34,"success":false}"#)
        let (store, _) = try Fixture.makeStore()
        let identity = try matrix(id: 999)
        let log = TMDBEventLog()

        let result = try #require(try await detail(identity, router: router, store: store, onRejected: { key in
            log.append("rejected \(key.id)")
        }))

        #expect(router.paths == ["/3/movie/999", searchPath, moviePath])
        #expect(log.events == ["rejected 999"])
        #expect(result.match.details.tmdbID == 603)
        #expect(result.isComplete)
    }

    // MARK: - Warm und nach Quellenaktualisierung

    /// Voraussetzungen: eine erfolgreiche kalte Auflösung davor (gültige Werkzeile **und** gültige
    /// reiche Angaben), gleiche Sprache, keine Quellenaktualisierung dazwischen.
    @Test func warmCostsNoRequestAtAll() async throws {
        let router = try matrixRouter()
        let (store, _) = try Fixture.makeStore()
        _ = try await detail(try matrix(id: 603), router: router, store: store)
        let before = router.urls.count

        let result = try #require(try await detail(try matrix(id: 603), router: router, store: store))

        #expect(router.urls.count == before)
        #expect(result.rich != nil && result.isComplete)
    }

    /// Voraussetzungen: warmer Stand mit Quelle A; danach stempelt die Quelle eine **spätere**
    /// Aktualisierung. Die Werkzeile bleibt gültig, nur die reichen Angaben nicht → genau ein Abruf.
    @Test @MainActor func afterASourceRefreshExactlyOneRequestRefreshesTheRichDetail() async throws {
        let router = try matrixRouter()
        let (store, container) = try Fixture.makeStore()
        let source = UUID()
        _ = try await detail(
            try matrix(id: 603), router: router, store: store, sourceID: source,
            now: Date().addingTimeInterval(-60)
        )
        let context = ModelContext(container)
        context.insert(CachedSourceMeta(sourceID: source, lastRefreshedAt: Date().addingTimeInterval(-30)))
        try context.save()
        let before = router.urls.count

        let result = try #require(try await detail(
            try matrix(id: 603), router: router, store: store, sourceID: source
        ))

        #expect(router.urls.count == before + 1)
        #expect(router.paths.last == moviePath)
        #expect(result.rich != nil)
        #expect(result.isComplete)
        // Danach ist der Stand wieder gültig: kein weiterer Abruf.
        _ = try await detail(try matrix(id: 603), router: router, store: store, sourceID: source)
        #expect(router.urls.count == before + 1)
    }

    // MARK: - Sprachwechsel

    /// Voraussetzungen: gespeicherte deutsche Vollzeile **mit** gültigen reichen Angaben, Inhaltssprache
    /// jetzt Englisch → die Zeile gilt als Teil-Zeile und wird einmal vervollständigt.
    @Test func aLanguageSwitchCostsExactlyOneRequest() async throws {
        let router = try matrixRouter()
        let (store, _) = try Fixture.makeStore()
        try await store.store(Fixture.details(603), searchKey: nameKey)
        try await store.storeRichDetail(storedRich, tmdbID: 603, mediaType: .movie, sourceID: nil, fetchedAt: Date().addingTimeInterval(-10))

        let result = try #require(try await detail(try matrix(id: 603), router: router, store: store, language: .english))

        #expect(router.paths == [moviePath])
        #expect(result.isComplete)
    }

    /// Voraussetzungen: wie oben, aber der Abruf scheitert (HTTP 500). Beide Texte stehen aus dem
    /// Speicher, die gespeicherten reichen Angaben bleiben sichtbar, die Seite gilt als unfertig.
    @Test func aLanguageSwitchKeepsBothTextsReadableWhenTheFetchFails() async throws {
        let router = TMDBRoutedTransport()
        router.respond(moviePath, status: 500, json: "{}")
        let (store, _) = try Fixture.makeStore()
        try await store.store(Fixture.details(603), searchKey: nameKey)
        try await store.storeRichDetail(storedRich, tmdbID: 603, mediaType: .movie, sourceID: nil, fetchedAt: Date().addingTimeInterval(-10))

        let result = try #require(try await detail(try matrix(id: 603), router: router, store: store, language: .english))

        #expect(router.paths == [moviePath])
        #expect(result.match.details.plotDeu == "Deutscher Plot")
        #expect(result.match.details.plotEng == "English plot")
        #expect(result.rich == storedRich)
        #expect(!result.isComplete)
    }

    /// Voraussetzungen: gespeicherte deutsche Vollzeile **ohne** reiche Angaben, Sprachwechsel,
    /// Abruf → 401. Genau eine Anfrage: nach dem Detailversuch der Vervollständigung folgt kein
    /// zweiter `fullDetails`; der Abdruck wird einmal gemeldet.
    @Test func aLanguageSwitchWith401AndNoRichDetailStaysAtOneRequest() async throws {
        let router = TMDBRoutedTransport()
        router.respond(moviePath, status: 401, json: #"{"status_code":7}"#)
        let recorder = TMDBRejectionRecorder()
        let (store, _) = try Fixture.makeStore()
        try await store.store(Fixture.details(603), searchKey: nameKey)

        let result = try #require(try await detail(
            try matrix(id: 603), router: router, store: store, language: .english, recorder: recorder
        ))

        #expect(router.paths == [moviePath])
        #expect(recorder.fingerprints == ["fp-test"])
        #expect(result.rich == nil)
        #expect(!result.isComplete)
        #expect(result.match.details.plotDeu == "Deutscher Plot")
    }

    // MARK: - Zurückgewiesene Kennung mit Teil-Zeile

    /// Voraussetzungen: gespeicherte **Teil**-Zeile unter dem Namen, Kennung 999 → 404, Suche ohne
    /// Treffer. Die Teil-Zeile bleibt als Rückfall; nach dem Detailversuch (404 + Suche = 2 Anfragen)
    /// gibt es keinen zusätzlichen Detailabruf.
    @Test func aRejectedIDWithAPartialRowAndAnEmptySearchDoesNotFetchDetailsAgain() async throws {
        let router = TMDBRoutedTransport()
        router.respond("/3/movie/999", status: 404, json: "{}")
        router.respond(searchPath, json: TMDBLoaderBed.emptySearch)
        router.respond(moviePath, data: try fullData())
        let (store, _) = try Fixture.makeStore()
        try await store.store(Fixture.details(603, full: false), searchKey: nameKey)

        let result = try #require(try await detail(try matrix(id: 999), router: router, store: store))

        #expect(router.paths == ["/3/movie/999", searchPath])
        #expect(result.match.details.tmdbID == 603)
        #expect(!result.match.details.hasFullDetails)
        #expect(!result.isComplete)
    }

    /// Voraussetzungen: wie oben, aber die Suche scheitert (HTTP 500) → Teil-Zeile mit
    /// `completionError`, ebenfalls 2 Anfragen.
    @Test func aRejectedIDWithAPartialRowAndAFailingSearchKeepsThePartialRow() async throws {
        let router = TMDBRoutedTransport()
        router.respond("/3/movie/999", status: 404, json: "{}")
        router.respond(searchPath, status: 500, json: "{}")
        router.respond(moviePath, data: try fullData())
        let (store, _) = try Fixture.makeStore()
        try await store.store(Fixture.details(603, full: false), searchKey: nameKey)

        let result = try #require(try await detail(try matrix(id: 999), router: router, store: store))

        #expect(router.paths == ["/3/movie/999", searchPath])
        #expect(result.match.details.tmdbID == 603)
        #expect(!result.isComplete)
    }

    // MARK: - Ohne Zugang

    /// Voraussetzungen: gültige Vollzeile **und** gültige reiche Angaben im Speicher, keine
    /// Zugangsmittel. Die Fabrik wird nie gerufen, es gibt keine Anfrage.
    @Test func withoutAccessButWithStoredDataTheDetailIsStillComplete() async throws {
        let (store, _) = try Fixture.makeStore()
        try await store.store(Fixture.details(603), searchKey: nameKey)
        try await store.storeRichDetail(storedRich, tmdbID: 603, mediaType: .movie, sourceID: nil, fetchedAt: Date().addingTimeInterval(-10))
        let calls = LoaderBed.AccessCounter()

        let result = try #require(try await TMDBEnrichment.detail(
            for: try matrix(id: 603), store: store, language: .german, makeAccess: { calls.increment(); return nil }
        ))

        #expect(calls.count == 0)
        #expect(result.match.details.tmdbID == 603)
        #expect(result.rich == storedRich)
        #expect(result.isComplete)
    }

    /// Voraussetzungen: gespeichert ist nur die **Teil**-Zeile, keine Zugangsmittel → sichtbar, unfertig.
    @Test func cachedMatchReturnsAPartialRowWithoutAnyAccessOrRequest() async throws {
        let (store, _) = try Fixture.makeStore()
        try await store.store(Fixture.details(603, full: false), searchKey: nameKey)

        let identity = try matrix()
        let match = try #require(await TMDBEnrichment.cachedMatch(for: identity, store: store, language: .german))

        #expect(match.details.tmdbID == 603)
        #expect(!match.details.hasFullDetails)
    }

    // MARK: - Überholter Abruf

    /// Voraussetzungen: zwei gleichzeitige Detailaufrufe auf leerem Speicher mit Kennung 603. Der
    /// ältere (Stempel −20 s) hängt am Netz, der neuere (−10 s) wird zuerst fertig. Der ältere darf
    /// nicht seine eigene (überholte) Antwort zeigen, sondern den gültigen Stand des Speichers.
    @Test func anOvertakenRichFetchReturnsTheStoresValidNewerState() async throws {
        let (gateStream, gate) = AsyncStream<Void>.makeStream()
        let counter = TMDBEventLog()
        let slow = try fullData(runtime: 111)
        let fast = try fullData(runtime: 222)
        let router = TMDBRoutedTransport()
        router.route(moviePath) { _ in
            counter.append("request")
            if counter.events.count == 1 {
                var iterator = gateStream.makeAsyncIterator()
                _ = await iterator.next()
                return TMDBTransport.Response(statusCode: 200, data: slow)
            }
            return TMDBTransport.Response(statusCode: 200, data: fast)
        }
        let (store, _) = try Fixture.makeStore()
        let identity = try matrix(id: 603)

        let older = Task { try await detail(identity, router: router, store: store, now: Date().addingTimeInterval(-20)) }
        while counter.events.isEmpty { try await Task.sleep(for: .milliseconds(10)) }
        let newer = try #require(try await detail(identity, router: router, store: store, now: Date().addingTimeInterval(-10)))
        gate.finish()
        let olderResult = try #require(try await older.value)

        #expect(newer.rich?.runtimeMinutes == 222)
        #expect(olderResult.rich?.runtimeMinutes == 222, "Der ältere Abruf liefert den gültigen, neueren Stand.")
        #expect(router.urls.count == 2)
    }

    // MARK: - 401 und Abbruch

    /// Voraussetzungen: leerer Speicher, Kennung 603, Abruf → 401. Keine Wiederholung; der Abdruck
    /// wird genau einmal gemeldet; ohne Zeile gibt es kein Ergebnis.
    @Test func a401IsReportedExactlyOnce() async throws {
        let router = TMDBRoutedTransport()
        router.respond(moviePath, status: 401, json: #"{"status_code":7}"#)
        let recorder = TMDBRejectionRecorder()
        let (store, _) = try Fixture.makeStore()

        let result = try await detail(try matrix(id: 603), router: router, store: store, recorder: recorder)

        #expect(result == nil)
        #expect(router.paths == [moviePath])
        #expect(recorder.fingerprints == ["fp-test"])
    }

    /// Voraussetzungen: Aufrufer ist vor dem Start abgebrochen. Der Abbruch wird geworfen, nie
    /// als „kein Treffer" verschluckt, und es geht keine Anfrage hinaus.
    @Test func cancellationStaysCancellation() async throws {
        let router = try matrixRouter()
        let (store, _) = try Fixture.makeStore()
        let identity = try matrix(id: 603)

        let task = Task { () -> TMDBEnrichment.Detail? in
            while !Task.isCancelled { await Task.yield() }
            return try await detail(identity, router: router, store: store)
        }
        task.cancel()

        await #expect(throws: CancellationError.self) { try await task.value }
        #expect(router.urls.isEmpty)
    }

    // MARK: - Kennungen

    /// Voraussetzungen: Vollzeile 603 (IMDb tt0133093) unter dem Namen gespeichert. Mit passender
    /// Kennung vertrauenswürdig; ohne Kennung zählt das Katalogjahr; unbekannte Kennung → `nil`.
    @Test func identifiersComeFromTheStoreWithAndWithoutAProviderID() async throws {
        let (store, _) = try Fixture.makeStore()
        try await store.store(Fixture.details(603), searchKey: nameKey)

        let known = try matrix(id: 603)
        let byName = try matrix()
        let byID = try #require(await TMDBEnrichment.identifiers(for: known, store: store, language: .german))
        #expect(byID == TMDBEnrichment.Identifiers(tmdbID: 603, imdbID: "tt0133093", quality: .trusted))

        let byNameWithYear = try #require(await TMDBEnrichment.identifiers(
            for: byName, catalogYear: 1999, store: store, language: .german
        ))
        #expect(byNameWithYear.tmdbID == 603)
        #expect(byNameWithYear.quality == .trusted)

        let byNameWithoutYear = try #require(await TMDBEnrichment.identifiers(for: byName, store: store, language: .german))
        #expect(byNameWithoutYear.quality == .weak)

        let unknown = try matrix(id: 604)
        #expect(await TMDBEnrichment.identifiers(for: unknown, store: store, language: .german) == nil)
    }
}

// MARK: - Quellenaktualisierung und bestätigt tote Nummern

extension TMDBEnrichmentTests {
    /// Voraussetzungen: warmer Stand (alte Werkzeile, Laufzeit 100), danach eine Quellenaktualisierung; TMDB
    /// antwortet jetzt mit **anderem** Plakat, Genre und anderer Laufzeit. Genau ein Abruf, und der Stand ist
    /// in sich stimmig (neue Zeile **und** neue Laufzeit, Güte neu berechnet); der nächste Besuch kostet 0.
    @Test @MainActor func aSourceRefreshReturnsTheNewWorkRowTogetherWithTheNewRuntime() async throws {
        let oldRouter = TMDBRoutedTransport()
        oldRouter.respond(moviePath, data: try tmdbFixtureObject("tmdb2-movie-full") { object in
            object["runtime"] = 100
            object["poster_path"] = "/alt.jpg"
            object["genres"] = [["id": 1, "name": "Alt"]]
        })
        let newRouter = TMDBRoutedTransport()
        newRouter.respond(moviePath, data: try tmdbFixtureObject("tmdb2-movie-full") { object in
            object["runtime"] = 177
            object["poster_path"] = "/neu.jpg"
            object["genres"] = [["id": 2, "name": "Neu"]]
        })
        let (store, container) = try Fixture.makeStore()
        let source = UUID()
        let first = try #require(try await detail(
            try matrix(id: 603), router: oldRouter, store: store, sourceID: source, now: Date().addingTimeInterval(-60)
        ))
        let context = ModelContext(container)
        context.insert(CachedSourceMeta(sourceID: source, lastRefreshedAt: Date().addingTimeInterval(-30)))
        try context.save()

        let renewed = try #require(try await detail(try matrix(id: 603), router: newRouter, store: store, sourceID: source))
        let next = try #require(try await detail(try matrix(id: 603), router: newRouter, store: store, sourceID: source))

        #expect(first.match.details.genre == "Alt" && first.rich?.runtimeMinutes == 100)
        #expect(newRouter.urls.count == 1, "Genau ein Abruf nach der Quellenaktualisierung.")
        #expect(renewed.match.details.posterURL?.hasSuffix("neu.jpg") == true, "Die neue Werkzeile, nicht die alte.")
        #expect(renewed.match.details.genre == "Neu")
        #expect(renewed.rich?.runtimeMinutes == 177)
        #expect(renewed.match.quality == .trusted && renewed.isComplete)
        #expect(next.match == renewed.match && next.rich == renewed.rich)
        #expect(newRouter.urls.count == 1, "Nächster Besuch: 0 Anfragen.")
    }

    /// Voraussetzungen: gespeicherte **Teil**-Zeile unter der Anbieter-Kennung 603, deren Vollabruf mit 404
    /// antwortet, danach eine leere Suche. Die Nummer ist als tot bestätigt: kein Treffer (nicht dieselbe
    /// Zeile erneut), genau zwei Anfragen. Ein Fehler (statt eines Fehltreffers) bliebe dagegen sichtbar.
    @Test func aDeadStoredNumberWithAnEmptySearchIsAConfirmedMiss() async throws {
        let router = TMDBRoutedTransport()
        router.respond(moviePath, status: 404, json: "{}")
        router.respond(searchPath, json: TMDBLoaderBed.emptySearch)
        let (store, _) = try Fixture.makeStore()
        try await store.store(Fixture.details(603, full: false), searchKey: nameKey)

        let result = try await detail(try matrix(id: 603), router: router, store: store)

        #expect(result == nil, "Ein bestätigter Fehltreffer liefert nichts, auch nicht die tote Zeile.")
        #expect(router.paths == [moviePath, searchPath])
    }

    /// Voraussetzungen: **Teil**-Zeile unter Kennung 603 **und** Namen, Vollabruf 404, Titelsuche scheitert
    /// (HTTP 500). Die per 404 bestätigte Nummer ist kein Rückfall — weder jetzt noch beim nächsten Besuch
    /// ohne Anbieter-Kennung (der Lookup entscheidet, die Fassade liest nicht selbst nach).
    @Test func aNumberConfirmedDeadIsNeverTheFallbackAfterASearchError() async throws {
        let router = TMDBRoutedTransport()
        router.respond(moviePath, status: 404, json: "{}")
        router.respond(searchPath, status: 500, json: "{}")
        let (store, _) = try Fixture.makeStore()
        try await store.store(Fixture.details(603, full: false), searchKey: nameKey)

        let withID = try await detail(try matrix(id: 603), router: router, store: store)
        let withoutID = try await detail(try matrix(), router: router, store: store)

        #expect(withID == nil, "Eine mit 404 bestätigte Nummer ist kein Rückfall.")
        #expect(withoutID == nil, "Auch beim nächsten Besuch ohne Kennung nicht: dieselbe 404-Kette, kein Rückfall.")
    }

    /// Kontrollfall: nur ein Netzfehler, **kein** 404 — die gespeicherte Teil-Zeile ist der zulässige Rückfall.
    @Test func aPlainNetworkErrorKeepsTheStoredPartialRowAsFallback() async throws {
        let router = TMDBRoutedTransport()
        router.respond(moviePath, status: 500, json: "{}")
        router.respond(searchPath, status: 500, json: "{}")
        let (store, _) = try Fixture.makeStore()
        try await store.store(Fixture.details(603, full: false), searchKey: nameKey)

        let result = try #require(try await detail(try matrix(), router: router, store: store))

        #expect(result.match.details.tmdbID == 603 && !result.match.details.hasFullDetails)
        #expect(!result.isComplete)
    }

    /// Voraussetzungen: Kennung 603 → 404; unter dem Namen liegt eine **Vollzeile** 700 mit nach einer
    /// Quellenaktualisierung veralteten reichen Angaben. Genau zwei Abrufe (603, 700); die erneuerte Zeile 700
    /// und ihre neue Laufzeit stehen zusammen, die Güte folgt der Namensauflösung (kein Jahr, keine Kennung →
    /// schwach). Nach der Rückweisung kostet der nächste Besuch (ohne Kennung) keinen Abruf.
    @Test @MainActor func aRejectedIDWithARefreshedNameRowReturnsTheRefreshedWork() async throws {
        let router = TMDBRoutedTransport()
        router.respond(moviePath, status: 404, json: "{}")
        router.respond("/3/movie/700", data: try tmdbFixtureObject("tmdb2-movie-full") { object in
            object["id"] = 700
            object["runtime"] = 177
            object["poster_path"] = "/neu.jpg"
            object["genres"] = [["id": 2, "name": "Neu"]]
        })
        let (store, container) = try Fixture.makeStore()
        let source = UUID()
        try await store.store(
            Fixture.details(700, poster: "https://image.tmdb.org/t/p/w500/alt.jpg"), searchKey: nameKey,
            fetchedAt: Date(timeIntervalSinceNow: -120)
        )
        try await store.storeRichDetail(
            storedRich, tmdbID: 700, mediaType: .movie, sourceID: source, fetchedAt: Date(timeIntervalSinceNow: -90)
        )
        let context = ModelContext(container)
        context.insert(CachedSourceMeta(sourceID: source, lastRefreshedAt: Date(timeIntervalSinceNow: -30)))
        try context.save()

        let result = try #require(try await detail(try matrix(id: 603), router: router, store: store, sourceID: source))
        let afterFirst = router.urls.count
        let next = try #require(try await detail(try matrix(), router: router, store: store, sourceID: source))

        #expect(router.paths == ["/3/movie/603", "/3/movie/700"], "Genau zwei Abrufe: 603 (404) und 700.")
        #expect(result.match.details.tmdbID == 700)
        #expect(result.match.details.posterURL?.hasSuffix("neu.jpg") == true, "Die erneuerte Zeile, nicht die alte.")
        #expect(result.rich?.runtimeMinutes == 177)
        #expect(result.match.quality == .weak, "Güte der Namensauflösung ohne Kennung und Jahr.")
        #expect(result.isComplete)
        #expect(next.match.details == result.match.details && next.rich == result.rich)
        #expect(router.urls.count == afterFirst, "Nächster Besuch: 0 Abrufe.")
    }

    /// Voraussetzungen: gültige Vollzeile 603 unter Kennung 603, reiche Angaben fehlen (Ergänzungsabruf nötig).
    /// Der Ergänzungsabruf liefert 404; die Suche nennt zuerst die tote 603 und dann die lebende 604. Erwartet:
    /// Rückweisungsmeldung **vor** der Suche, 603 nur einmal angefragt, Treffer 604 mit **seinen** Angaben, höchstens
    /// drei Anfragen. Der Folgebesuch mit der gemerkten Rückweisung (Identität ohne Kennung) kostet 0 Anfragen.
    @Test @MainActor func aDeadSupplementFetchRejectsTheKeyAndFallsBackToTheSearch() async throws {
        let router = TMDBRoutedTransport()
        router.respond(moviePath, status: 404, json: "{}")
        router.respond(searchPath, json: TMDBLoaderBed.search(
            TMDBLoaderBed.searchHit(603, "The Matrix"), TMDBLoaderBed.searchHit(604, "The Matrix")
        ))
        router.respond("/3/movie/604", data: try tmdbFixtureObject("tmdb2-movie-full") { object in
            object["id"] = 604
            object["runtime"] = 604
        })
        let (store, _) = try Fixture.makeStore()
        try await store.store(Fixture.details(603), searchKey: nameKey)
        let events = TMDBEventLog()
        let source = UUID()

        let result = try #require(try await detail(
            try matrix(id: 603), router: router, store: store, sourceID: source,
            onRejected: { key in events.append("rejected(\(key.id))@\(router.paths.count)") }
        ))
        let afterFirst = router.urls.count
        let next = try #require(try await detail(try matrix(), router: router, store: store, sourceID: source))

        #expect(router.paths == [moviePath, searchPath, "/3/movie/604"], "Kennung, Suche, Detail des Treffers — 603 nur einmal.")
        #expect(events.events == ["rejected(603)@1"], "Gemeldet nach der 404 und vor der Suche.")
        #expect(result.match.details.tmdbID == 604)
        #expect(result.rich?.runtimeMinutes == 604, "Die eigenen Angaben des Treffers.")
        #expect(result.isComplete)
        #expect(next.match.details.tmdbID == 604 && router.urls.count == afterFirst, "Folgebesuch: 0 Anfragen.")
    }
}
