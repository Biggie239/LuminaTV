import Foundation
import IPTVModels
import IPTVSync
import SwiftData
import Testing
@testable import IPTVMetadata

/// Tests für das On-Scroll-Nachladen der Karten-Poster (B-433, seit B-902 PR 4a gegen TMDB):
/// cache-first, Fehltreffer-Memo mit Retry-Intervall (Cache-Check VOR dem Memo — Detail-Besuche
/// scheinen durch), Drossel (Überlauf wartet FIFO), Schlüssel-Tor. Netz via `TMDBRoutedTransport`
/// (Muster `TMDBLookupTests`), der jede Anfrage mitzählt.
@Suite struct CardArtworkLoaderTests {
    private typealias Bed = TMDBLoaderBed

    private static let matrixPoster = TMDBLoaderBed.posterURL(169)

    /// Anzahl aller Anfragen an TMDB.
    private func requests(_ bed: Bed.Bed) -> Int { bed.router.urls.count }

    @Test func missFetchesOnceThenServesFromCache() async throws {
        let bed = try Bed.make(Bed.movieRouter(169, "The Matrix"))

        let first = await bed.loader.posterURL(title: "The Matrix", mediaType: .movie)
        #expect(first == Self.matrixPoster)
        #expect(requests(bed) == 1, "Ein Poster kostet nur die Suche; der Suchtreffer trägt Plakat und Szenenbild schon.")

        // Zweiter Aufruf: Treffer liegt im TMDBTitleStore — kein weiterer Netzabruf.
        let second = await bed.loader.posterURL(title: "The Matrix", mediaType: .movie)
        #expect(second == first)
        #expect(requests(bed) == 1)
    }

    @Test func noMatchIsMemoizedWithinRetryInterval() async throws {
        let router = TMDBRoutedTransport()
        router.respond("/3/search/movie", json: Bed.emptySearch)
        let bed = try Bed.make(router)
        let start = Date()

        let first = await bed.loader.posterURL(title: "Unbekannt", mediaType: .movie, now: start)
        #expect(first == nil)
        #expect(requests(bed) == 1)

        // Im Retry-Intervall: kein zweiter Netzversuch.
        let second = await bed.loader.posterURL(title: "Unbekannt", mediaType: .movie, now: start.addingTimeInterval(60))
        #expect(second == nil)
        #expect(requests(bed) == 1)

        // Nach Ablauf: erneuter Versuch.
        let third = await bed.loader.posterURL(
            title: "Unbekannt", mediaType: .movie, now: start.addingTimeInterval(16 * 60)
        )
        #expect(third == nil)
        #expect(requests(bed) == 2)
    }

    @Test func cacheFillWinsOverMissMemo() async throws {
        let router = TMDBRoutedTransport()
        router.respond("/3/search/movie", json: Bed.emptySearch)
        let bed = try Bed.make(router)

        let start = Date()
        _ = await bed.loader.posterURL(title: "Der Film", mediaType: .movie, now: start)
        #expect(requests(bed) == 1)

        // Detail-Besuch füllt den Cache (gleicher Suchschlüssel) — der Memo-Eintrag darf den
        // Cache-Treffer NICHT verdecken.
        let key = try #require(TitleSearchKey.make(title: "Der Film", mediaType: .movie, year: nil))
        try await bed.store.store(Bed.details(7, poster: "https://image.tmdb.org/t/p/w500/p.jpg"), searchKey: key)
        let cached = await bed.loader.posterURL(title: "Der Film", mediaType: .movie, now: start.addingTimeInterval(60))
        #expect(cached == "https://image.tmdb.org/t/p/w500/p.jpg")
        #expect(requests(bed) == 1)
    }

    /// Eine Zeile ohne Poster ist **die** Antwort (der Dienst kennt den Titel, hat aber kein Bild) —
    /// `TMDBLookup` fragt sie nicht erneut, bis sie abläuft.
    @Test func posterlessCacheRowIsTheAnswerAndNotAskedAgain() async throws {
        let bed = try Bed.make(Bed.movieRouter(169, "The Matrix"))
        let key = try #require(TitleSearchKey.make(title: "The Matrix", mediaType: .movie, year: nil))
        try await bed.store.store(Bed.details(169, poster: nil, full: false), searchKey: key)

        let poster = await bed.loader.posterURL(title: "The Matrix", mediaType: .movie)

        #expect(poster == nil)
        #expect(requests(bed) == 0)
    }

    @Test func throttleWaitsWhenAtCapacity() async throws {
        // Blockierender Transport: der erste Lookup hängt im Netzpfad, bis das Gate öffnet.
        let (gateStream, gateContinuation) = AsyncStream<Void>.makeStream()
        let router = TMDBRoutedTransport()
        router.route("/3/search/movie") { _ in
            var iterator = gateStream.makeAsyncIterator()
            _ = await iterator.next()
            return TMDBTransport.Response(statusCode: 200, data: Data(Bed.search(Bed.searchHit(1, "Titel Eins")).utf8))
        }
        let bed = try Bed.make(router, maxConcurrent: 1)

        let firstTask = Task { await bed.loader.posterURL(title: "Titel Eins", mediaType: .movie) }
        // Warten, bis der erste Lookup wirklich im Netzpfad hängt.
        while requests(bed) < 1 {
            try await Task.sleep(for: .milliseconds(10))
        }

        // Kapazität erschöpft: zweiter Aufruf WARTET (kein Skip: One-Shot-
        // Karten-Tasks würden sonst beim Grid-Burst dauerhaft leer bleiben) und läuft nach
        // der Freigabe durch — beide Titel wurden am Ende gesucht.
        let secondTask = Task { await bed.loader.posterURL(title: "Titel Zwei", mediaType: .movie) }
        try await Task.sleep(for: .milliseconds(100))
        #expect(requests(bed) == 1)

        gateContinuation.finish()
        _ = await firstTask.value
        _ = await secondTask.value
        #expect(requests(bed) == 2)
    }

    @Test func zeroConcurrencyLimitStillStartsLookup() async throws {
        let bed = try Bed.make(Bed.movieRouter(169, "The Matrix"), maxConcurrent: 0)

        let task = Task { await bed.loader.posterURL(title: "The Matrix", mediaType: .movie) }
        try await Task.sleep(for: .milliseconds(100))
        #expect(requests(bed) == 1)

        task.cancel()
        _ = await task.value
    }

    @Test func cancelledWaiterLeavesQueueImmediately() async throws {
        // Ein an der Drossel wartender Task, der abgebrochen wird (Zelle
        // scrollt weg), muss die Warteschlange SOFORT verlassen — nicht als tote Continuation
        // bis zur nächsten Freigabe verharren und dann durch abgebrochene Tasks abfließen.
        let (gateStream, gateContinuation) = AsyncStream<Void>.makeStream()
        let router = TMDBRoutedTransport()
        router.route("/3/search/movie") { _ in
            var iterator = gateStream.makeAsyncIterator()
            _ = await iterator.next()
            return TMDBTransport.Response(statusCode: 200, data: Data(Bed.search(Bed.searchHit(1, "Titel Eins")).utf8))
        }
        let bed = try Bed.make(router, maxConcurrent: 1)

        // Erster Lookup belegt den einzigen Slot und hängt im Netzpfad.
        let firstTask = Task { await bed.loader.posterURL(title: "Titel Eins", mediaType: .movie) }
        while requests(bed) < 1 {
            try await Task.sleep(for: .milliseconds(10))
        }

        // Zweiter reiht sich an der Drossel ein …
        let secondTask = Task { await bed.loader.posterURL(title: "Titel Zwei", mediaType: .movie) }
        try await Task.sleep(for: .milliseconds(50))
        #expect(await bed.loader.pendingWaiterCountForTesting == 1)

        // … Abbruch nimmt ihn SOFORT aus der Schlange (die Continuation resümiert innerhalb
        // von `cancelWaiter`, bevor `secondTask.value` zurückkommt).
        secondTask.cancel()
        _ = await secondTask.value
        #expect(await bed.loader.pendingWaiterCountForTesting == 0)

        // Freigabe des ersten Slots findet keinen Wartenden mehr — der abgebrochene Task hat
        // nie das Netz berührt.
        gateContinuation.finish()
        _ = await firstTask.value
        #expect(requests(bed) == 1)
    }

    @Test func transientErrorsAreNotMemoized() async throws {
        // Netz-/Clientfehler dürfen NICHT als „kein Treffer" memoiert werden —
        // das nächste Erscheinen versucht sofort erneut (hier: Fehler → dann Erfolg).
        let attempts = LoaderBed.AccessCounter()
        let router = TMDBRoutedTransport()
        router.route("/3/search/movie") { _ in
            attempts.increment()
            if attempts.count == 1 { throw URLError(.notConnectedToInternet) }
            return TMDBTransport.Response(statusCode: 200, data: Data(Bed.search(Bed.searchHit(169, "The Matrix")).utf8))
        }
        let bed = try Bed.make(router)

        let start = Date()
        let failed = await bed.loader.posterURL(title: "The Matrix", mediaType: .movie, now: start)
        #expect(failed == nil)

        // Sofortiger zweiter Versuch (weit VOR dem Memo-Intervall) geht wieder ins Netz.
        let second = await bed.loader.posterURL(title: "The Matrix", mediaType: .movie, now: start.addingTimeInterval(1))
        #expect(second == Self.matrixPoster)
        #expect(requests(bed) == 2)
    }

    /// Früher „disabledOrMissingKeyNeverFetches": Den Schalter gibt es nicht mehr; übrig ist das
    /// Schlüssel-Tor. Ohne Schlüssel geht kein Netzaufruf hinaus.
    @Test func missingTokenNeverFetches() async throws {
        let bed = try Bed.make(Bed.movieRouter(169, "The Matrix"), hasToken: false)

        #expect(await bed.loader.posterURL(title: "The Matrix", mediaType: .movie) == nil)
        #expect(await bed.loader.backdropURL(title: "The Matrix", mediaType: .movie) == nil)
        #expect(requests(bed) == 0)
    }

    /// Der fehlende Schlüssel ist kein Befund über den Titel: Er darf nichts memoieren und keinen
    /// Cooldown öffnen, sonst bliebe die Karte nach dem Eintreffen des Schlüssels noch minutenlang leer.
    @Test func aMissingTokenLeavesNoMemoAndNoCooldown() async throws {
        let router = Bed.movieRouter(169, "The Matrix")
        let tokenAvailable = LoaderBed.AccessCounter()
        let store = try TMDBStoreFixture.makeStore()
        let loader = CardArtworkLoader(
            store: store.store,
            makeAccess: { tokenAvailable.count == 0 ? nil : Bed.access(router) }
        )
        let start = Date()

        #expect(await loader.posterURL(title: "The Matrix", mediaType: .movie, now: start) == nil)
        tokenAvailable.increment()
        let later = await loader.posterURL(title: "The Matrix", mediaType: .movie, now: start.addingTimeInterval(1))

        #expect(later == Self.matrixPoster)
    }

    /// Der Zugang entsteht erst NACH dem Blick in den Cache (Plan Abschnitt 4): Ein Gerät ohne Schlüssel
    /// zeigt, was schon gespeichert ist — Offline-Kaltstart.
    @Test func theCacheIsServedWithoutAnyToken() async throws {
        let bed = try Bed.make(TMDBRoutedTransport(), hasToken: false)
        let key = try #require(TitleSearchKey.make(title: "Der Film", mediaType: .movie, year: nil))
        try await bed.store.store(Bed.details(7, poster: "https://image.tmdb.org/t/p/w500/p.jpg"), searchKey: key)

        let poster = await bed.loader.posterURL(title: "Der Film", mediaType: .movie)

        #expect(poster == "https://image.tmdb.org/t/p/w500/p.jpg")
        #expect(bed.accessCalls.count == 0, "Ein Cache-Treffer braucht den Zugang nicht einmal zu bilden.")
    }
}

extension CardArtworkLoaderTests {
    /// Früher „providerPosterPreventsLookup": Der Riegel am Anbieter-Cover ist weg (B-902, F4) — auch
    /// eine Kachel mit eigenem Cover holt ihren TMDB-Treffer, denn Plakat **und** Wertung hängen daran.
    /// Welches Bild die Kachel zeigt, entscheidet die Anzeige mit der Zuordnungsgüte (`TMDBCardRules`).
    @Test func providerPosterNoLongerPreventsTheLookup() async throws {
        let bed = try Bed.make(Bed.movieRouter(169, "The Matrix"))

        let poster = await bed.loader.posterURL(
            title: "The Matrix", mediaType: .movie,
            providerPosterURL: "https://provider.example/poster.jpg"
        )

        #expect(poster == Self.matrixPoster)
        #expect(requests(bed) == 1)
    }

    /// B-809: Anbieterposter unterdrückt den Backdrop-Nachschlag nicht. Bei TMDB trägt schon der
    /// Suchtreffer das Szenenbild — ein Vollabruf ist nicht nötig, es bleibt bei der einen Suche.
    @Test func providerPosterAllowsBackdropLookup() async throws {
        let bed = try Bed.make(Bed.movieRouter(169, "The Matrix"))

        let backdrop = await bed.loader.backdropURL(
            title: "The Matrix", mediaType: .movie,
            providerPosterURL: "https://provider.example/matrix-demo.jpg"
        )

        #expect(backdrop == Bed.backdropURL(169))
        #expect(bed.router.paths == ["/3/search/movie"])
    }

    @Test func backdropURLReturnsCachedBackdrop() async throws {
        let bed = try Bed.make(TMDBRoutedTransport())
        let key = try #require(TitleSearchKey.make(title: "Der Film", mediaType: .movie, year: nil))
        try await bed.store.store(
            Bed.details(7, poster: "https://image.tmdb.org/t/p/w500/p.jpg", backdrop: "https://image.tmdb.org/t/p/w1280/b.jpg"),
            searchKey: key
        )

        let backdrop = await bed.loader.backdropURL(title: "Der Film", mediaType: .movie)

        #expect(backdrop == "https://image.tmdb.org/t/p/w1280/b.jpg")
        #expect(requests(bed) == 0)
    }

    /// Früher „legacyTMDBRowDoesNotServeArtwork" (B-809, vergiftete Altzeilen). Heute gibt es zwei Alt-
    /// Tabellen, die der Lader nie liest: die TMDB-1.1-Tabelle und die TheTVDB-Tabelle der Builds
    /// 1.2 bis 1.4. Zeilen darin — auch mit Bildern — speisen kein Artwork („Update-Schutz").
    @Test func rowsOfTheOldTablesDoNotServeArtwork() async throws {
        let bed = try Bed.make(Bed.movieRouter(169, "The Matrix"))
        let key = try #require(TitleSearchKey.make(title: "The Matrix", mediaType: .movie, year: nil))
        let context = ModelContext(bed.container)
        context.insert(CachedEnrichment(
            tmdbID: 3, mediaTypeRawValue: TitleMediaType.movie.rawValue,
            posterURL: "https://image.tmdb.org/t/p/w500/alt.jpg",
            backdropURL: "https://image.tmdb.org/t/p/w1280/alt-bd.jpg",
            rating: "8.2", year: 1999, searchKey: key, matchedTitle: "The Matrix"
        ))
        context.insert(CachedTitleEnrichment(
            tvdbID: 169, mediaTypeRawValue: TitleMediaType.movie.rawValue, searchKey: key,
            posterURL: "https://artworks.thetvdb.com/banners/alt.jpg",
            backdropURL: "https://artworks.thetvdb.com/banners/alt-bd.jpg", year: 1999, hasFullDetails: true
        ))
        try context.save()

        let backdrop = await bed.loader.backdropURL(title: "The Matrix", mediaType: .movie)

        #expect(backdrop == Bed.backdropURL(169))
        #expect(await bed.loader.posterURL(title: "The Matrix", mediaType: .movie) == Self.matrixPoster)
        #expect(await bed.loader.cachedDetails(try TMDBStoreFixture.identity("The Matrix"))?.tmdbID == 169)
    }

    /// B-809: Cache-Hit über den Zweitnamen — zweiter Lookup ohne Netz. Ein Katalogname, der vom
    /// Detail-Titel abweicht, wird beim Schreiben zum Zweitnamen der Zeile.
    @Test func cacheHitViaAlternateSearchKeySkipsNetwork() async throws {
        let bed = try Bed.make(TMDBRoutedTransport())
        let mainKey = try #require(TitleSearchKey.make(title: "Vazio", mediaType: .movie, year: nil))
        let alternateKey = try #require(TitleSearchKey.make(title: "Vácuo", mediaType: .movie, year: nil))
        try await bed.store.store(
            Bed.details(
                42, poster: "https://image.tmdb.org/t/p/w500/vazio-poster.jpg",
                backdrop: "https://image.tmdb.org/t/p/w1280/vazio-backdrop.jpg"
            ),
            searchKey: mainKey, alternateSearchKey: alternateKey
        )

        let backdrop = await bed.loader.backdropURL(title: "Vácuo", mediaType: .movie)

        #expect(backdrop == "https://image.tmdb.org/t/p/w1280/vazio-backdrop.jpg")
        #expect(requests(bed) == 0)
    }

    /// Eine Volldetail-Zeile ohne Szenenbild: kein Treffer, kein Netz (die Zeile ist die Antwort),
    /// und der Cache-Read erscheint in der Messung.
    @Test func backdropURLReturnsNilWhenCacheHasNoBackdrop() async throws {
        let probe = PosterResolveProbe(flushCount: 100)
        let bed = try Bed.make(Bed.movieRouter(169, "The Matrix"), probe: probe)
        let key = try #require(TitleSearchKey.make(title: "The Matrix", mediaType: .movie, year: nil))
        try await bed.store.store(Bed.details(169, poster: Self.matrixPoster, backdrop: nil), searchKey: key)

        let backdrop = await bed.loader.backdropURL(title: "The Matrix", mediaType: .movie)

        #expect(backdrop == nil)
        #expect(requests(bed) == 0)
        let report = try #require(await probe.flush())
        #expect(report.counts[.network] == nil)
        #expect(report.counts[.enrichmentCache] == nil, "Die Zeile hat das angefragte Feld nicht: kein Treffer.")
        #expect((report.counts[.enrichmentCacheMiss] ?? 0) >= 1)
    }

    /// Früher „backdropURLCompletesAPartialRowWithoutSearching": Eine Teil-Zeile trug bei TheTVDB kein
    /// Szenenbild, die Bühne vervollständigte sie mit drei Abrufen. Bei TMDB tragen Suche und Kurzabruf
    /// das Szenenbild schon (B-902 PR 4a) — eine Teil-Zeile liefert es **ohne jede Anfrage**.
    @Test func aPartialRowServesItsBackdropWithoutAnyRequest() async throws {
        let bed = try Bed.make(Bed.movieRouter(169, "The Matrix"))
        let key = try #require(TitleSearchKey.make(title: "The Matrix", mediaType: .movie, year: nil))
        try await bed.store.store(
            Bed.details(169, poster: Self.matrixPoster, backdrop: Bed.backdropURL(169), full: false), searchKey: key
        )

        let backdrop = await bed.loader.backdropURL(title: "The Matrix", mediaType: .movie)

        #expect(backdrop == Bed.backdropURL(169))
        #expect(await bed.loader.posterURL(title: "The Matrix", mediaType: .movie) == Self.matrixPoster)
        #expect(requests(bed) == 0)
    }

    /// E2: Das Bühnen-Fenster fragt, wer ein Szenenbild hat. Eine Wertung spielt keine Rolle.
    @Test func identitiesWithBackdropNeedNothingButABackdrop() async throws {
        let bed = try Bed.make(TMDBRoutedTransport())
        let withBackdrop = try TMDBStoreFixture.identity("Mit Bild")
        let partial = try TMDBStoreFixture.identity("Nur Poster")
        let none = try TMDBStoreFixture.identity("Gar nichts")
        try await bed.store.store(Bed.details(1, backdrop: Bed.backdropURL(1)), searchKey: withBackdrop.searchKey)
        try await bed.store.store(Bed.details(2, backdrop: nil, full: false), searchKey: partial.searchKey)

        let found = await bed.loader.identitiesWithBackdrop([withBackdrop, partial, none])

        #expect(found == [withBackdrop])
        #expect(requests(bed) == 0, "Das Fenster liest nur den Bestand.")
    }

    /// Ein Poster-Befund ist kein Szenenbild-Befund. Ein Suchtreffer ohne Plakat, aber mit
    /// Szenenbild liefert das Szenenbild danach **aus derselben Zeile** — ohne neue Anfrage.
    @Test func aPosterlessPartialHitDoesNotBlockTheBackdrop() async throws {
        let router = TMDBRoutedTransport()
        router.respond("/3/search/movie", json: Bed.search(Bed.searchHit(169, "The Matrix", poster: false)))
        let bed = try Bed.make(router)
        let now = Date()

        #expect(await bed.loader.posterURL(title: "The Matrix", mediaType: .movie, now: now) == nil)
        #expect(bed.router.count(prefix: "/3/search") == 1)

        let backdrop = await bed.loader.backdropURL(title: "The Matrix", mediaType: .movie, now: now)

        #expect(backdrop == Bed.backdropURL(169))
        #expect(bed.router.urls.count == 1, "Das Szenenbild kommt aus der gespeicherten Zeile.")
    }

    /// Gegenprobe: Ein echter Titel-Fehltreffer (nichts gefunden) sperrt weiterhin beide Bildarten.
    @Test func aRealTitleMissStillBlocksBothArtworkKinds() async throws {
        let router = TMDBRoutedTransport()
        router.respond("/3/search/movie", json: Bed.emptySearch)
        let bed = try Bed.make(router)
        let now = Date()

        #expect(await bed.loader.posterURL(title: "Unbekannt", mediaType: .movie, now: now) == nil)
        #expect(await bed.loader.backdropURL(title: "Unbekannt", mediaType: .movie, now: now) == nil)

        #expect(requests(bed) == 1, "Der Titel-Fehltreffer gilt für Poster und Szenenbild.")

        // Und umgekehrt: erst das Szenenbild, dann das Poster.
        let second = try Bed.make(router)
        #expect(await second.loader.backdropURL(title: "Unbekannt", mediaType: .movie, now: now) == nil)
        #expect(await second.loader.posterURL(title: "Unbekannt", mediaType: .movie, now: now) == nil)
        #expect(second.router.urls.count == 2)
    }
}
