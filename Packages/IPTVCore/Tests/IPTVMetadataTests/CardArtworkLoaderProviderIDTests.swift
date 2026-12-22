import Foundation
import IPTVModels
import IPTVSync
import SwiftData
import Testing
@testable import IPTVMetadata

/// Gerätebeobachtung 2026-10-09: Im Raster fehlten Wertung und Anreicherung bei vielen Filmen, bis
/// die Detailseite einmal offen war. Das Raster suchte nur nach dem Namen; die Detailseite
/// fragte per Kennung. Mit der Kennung aus der Anbieter-Übersicht fragt jetzt auch das Raster so —
/// seit B-902 PR 4a bei TMDB **direkt**: Die Anbieter-Kennung *ist* die TMDB-Nummer (`GET /3/movie/{id}`),
/// der frühere Umweg über `search/remoteid` entfällt.
@Suite struct CardArtworkLoaderProviderIDTests {
    private typealias Bed = TMDBLoaderBed

    /// Router: Die Nummer 603 kennt TMDB, 1 und 2 sind zwei verschiedene Filme; jede andere Nummer ist
    /// unbekannt (404). Die Titelsuche findet „Ganz anderer Name" als 999.
    private func router() -> TMDBRoutedTransport {
        let router = TMDBRoutedTransport()
        router.respond("/3/movie/", status: 404, json: #"{"status_code":34,"success":false}"#)
        router.respond("/3/movie/603", json: Bed.detail(603, "The Matrix"))
        router.respond("/3/search/movie", json: Bed.search(Bed.searchHit(999, "Ganz anderer Name", year: 2001)))
        return router
    }

    private func identity(_ title: String, id: Int?) throws -> EnrichmentIdentity {
        try #require(EnrichmentIdentity(title: title, mediaType: .movie, providerTMDBID: id))
    }

    /// Der Katalogname passt zu keinem TMDB-Titel — die Namenssuche fände nichts. Mit Kennung
    /// geht die Anfrage direkt an den Titel.
    @Test func aProviderIDAsksForTheTitleDirectly() async throws {
        let bed = try Bed.make(router())

        let poster = await bed.loader.posterURL(title: "DE - Matrix 4K Remux", mediaType: .movie, tmdbID: 603)

        #expect(poster == Bed.posterURL(603))
        #expect(bed.router.paths == ["/3/movie/603"])
    }

    /// Danach liegt der Titel vor — auch für einen ZWEITEN Katalognamen desselben Films, der
    /// als Suchname nie hinterlegt wurde. Ohne Lesen unter der Kennung bliebe er ohne Poster.
    @Test func theRowIsFoundByIDEvenUnderADifferentCatalogName() async throws {
        let bed = try Bed.make(router())
        _ = await bed.loader.posterURL(title: "DE - Matrix 4K Remux", mediaType: .movie, tmdbID: 603)

        let sameFilmOtherName = try identity("EN - The Matrix (1999) UHD", id: 603)
        let details = await bed.loader.cachedDetails(sameFilmOtherName)
        let secondPoster = await bed.loader.posterURL(sameFilmOtherName)

        #expect(details?.tmdbID == 603)
        #expect(secondPoster == Bed.posterURL(603))
        // Kein zweiter Netzabruf: Der Treffer lag unter der Kennung.
        #expect(bed.router.urls.count == 1)
    }

    /// Eine Kennung, die TMDB nicht kennt, ist ein falscher Panel-Eintrag und kein Netzfehler:
    /// Die Namenssuche folgt wie ohne Kennung.
    @Test func anUnknownProviderIDFallsBackToTheTitleSearch() async throws {
        let bed = try Bed.make(router())

        let poster = await bed.loader.posterURL(title: "Ganz anderer Name", mediaType: .movie, tmdbID: 424_242)

        #expect(poster == Bed.posterURL(999))
        #expect(bed.router.paths == ["/3/movie/424242", "/3/search/movie"])
    }

    /// Derselbe Name wurde eben erst OHNE Kennung gesucht und nicht gefunden.
    /// Das gemerkte „nichts gefunden" gilt der Namenssuche — es darf den Abruf per Kennung
    /// nicht unterdrücken, etwa wenn der Titel nach einer Aktualisierung eine Kennung trägt.
    /// B-923: Bewusst ohne Sprachpräfix — sonst käme auf einem englischen Gerät die Zweitsuche dazu.
    @Test func aRememberedSearchMissDoesNotBlockTheLookupByID() async throws {
        let router = router()
        router.respond("/3/search/movie", json: Bed.emptySearch)
        let bed = try Bed.make(router)
        let now = Date()

        let withoutID = await bed.loader.posterURL(title: "Matrix 4K Remux", mediaType: .movie, now: now)
        let withID = await bed.loader.posterURL(title: "Matrix 4K Remux", mediaType: .movie, tmdbID: 603, now: now)

        #expect(withoutID == nil)
        #expect(withID == Bed.posterURL(603))
        #expect(bed.router.paths == ["/3/search/movie", "/3/movie/603"])
    }

    /// Zwei gleichnamige Filme mit verschiedenen Kennungen. Der erste liegt
    /// unter dem gemeinsamen Namen im Cache — der zweite darf dessen Poster nicht erben, sondern
    /// wird per Kennung selbst geholt. Exakter Abgleich der Kennung.
    @Test func aCachedNamesakeWithADifferentIDIsNotReused() async throws {
        let router = TMDBRoutedTransport()
        router.respond("/3/movie/1", json: Bed.detail(1, "Der Zwilling"))
        router.respond("/3/movie/2", json: Bed.detail(2, "Der Zwilling"))
        let bed = try Bed.make(router)

        let first = await bed.loader.posterURL(title: "Der Zwilling", mediaType: .movie, tmdbID: 1)
        let second = await bed.loader.posterURL(title: "Der Zwilling", mediaType: .movie, tmdbID: 2)

        #expect(first == Bed.posterURL(1))
        #expect(second == Bed.posterURL(2))
        #expect(bed.router.paths == ["/3/movie/1", "/3/movie/2"])
        #expect(await bed.loader.cachedDetails(try identity("Der Zwilling", id: 1))?.tmdbID == 1)
        #expect(await bed.loader.cachedDetails(try identity("Der Zwilling", id: 2))?.tmdbID == 2)
        // Eine dritte Kennung ohne eigene Zeile bekommt keine der beiden.
        #expect(await bed.loader.cachedDetails(try identity("Der Zwilling", id: 3)) == nil)
    }

    /// Kennt TMDB die Kennung nicht und findet auch die Namenssuche nichts, ist das ein
    /// gemerkter Fehltreffer — kein Netzfehler, der unbeteiligte Titel in die Pause schickte.
    @Test func anUnknownIDWithoutASearchHitIsRememberedAndOpensNoCooldown() async throws {
        let router = router()
        router.respond("/3/search/movie", json: Bed.emptySearch)
        let bed = try Bed.make(router)
        let now = Date()

        for _ in 0..<4 {
            _ = await bed.loader.posterURL(title: "Gibt es nicht", mediaType: .movie, tmdbID: 424_242, now: now)
        }
        // Einmal Kennung, einmal Suche — die drei Wiederholungen bedient das Memo.
        #expect(bed.router.paths == ["/3/movie/424242", "/3/search/movie"])

        let unrelated = await bed.loader.posterURL(title: "The Matrix", mediaType: .movie, tmdbID: 603, now: now)
        #expect(unrelated == Bed.posterURL(603))
    }

    /// `0` und negative Werte sind Panel-Platzhalter — sie lösen keinen Abruf per Kennung aus.
    @Test func placeholderIDsBehaveLikeNoID() async throws {
        let bed = try Bed.make(router())

        _ = await bed.loader.posterURL(title: "Ganz anderer Name", mediaType: .movie, tmdbID: 0)

        #expect(bed.router.paths == ["/3/search/movie"])
        #expect(await bed.loader.cachedDetails(try identity("Unbekannt", id: -1)) == nil)
    }

    // MARK: - Eine Leseregel, eine wirksame Identität

    /// Nach einer unbekannten Kennung und erfolgreicher Titelsuche liegt das Poster vor —
    /// die Details müssen aus derselben Zeile kommen.
    @Test func afterARejectedIDTheDetailsComeFromTheFallbackRow() async throws {
        let bed = try Bed.make(router())
        let card = try identity("Ganz anderer Name", id: 424_242)
        #expect(await bed.loader.cachedDetails(card) == nil, "Vorbedingung: noch nichts gelesen.")

        let poster = await bed.loader.posterURL(card)

        #expect(poster == Bed.posterURL(999))
        #expect(await bed.loader.cachedDetails(card)?.tmdbID == 999)
    }

    /// Die zurückgewiesene Kennung wird in derselben Sitzung nicht erneut erfragt: Die zweite,
    /// hinter der Drossel wartende Karte liest nach dem Slot schon die Zeile des Rückfalls.
    @Test func aRejectedIDIsNotAskedAgainInThisSession() async throws {
        let bed = try Bed.make(router(), maxConcurrent: 1)
        let card = try identity("Ganz anderer Name", id: 424_242)

        async let first = bed.loader.posterURL(card)
        async let second = bed.loader.posterURL(card)
        let posters = await [first, second]

        #expect(posters.allSatisfy { $0 == Bed.posterURL(999) })
        #expect(bed.router.paths == ["/3/movie/424242", "/3/search/movie"])
        // Auch eine später erscheinende Karte fragt nicht mehr nach der Kennung.
        _ = await bed.loader.posterURL(card)
        #expect(bed.router.paths == ["/3/movie/424242", "/3/search/movie"])
    }

    /// Die Zurückweisung ist ein sicherer Befund und wird sofort gemerkt —
    /// auch wenn die Titelsuche danach scheitert. Sonst fragte jede weitere Kachel dieselbe Kennung
    /// erneut. Die Titelsuche selbst bleibt wiederholbar.
    @Test func aRejectedIDIsRememberedEvenIfTheFollowingSearchFails() async throws {
        let router = router()
        let searchAttempts = LoaderBed.AccessCounter()
        router.route("/3/search/movie") { _ in
            searchAttempts.increment()
            // Erste Suche: unlesbare Antwort (zählt als Fehler, nicht als Fehltreffer).
            if searchAttempts.count == 1 { return TMDBTransport.Response(statusCode: 200, data: Data("kaputt".utf8)) }
            return TMDBTransport.Response(
                statusCode: 200, data: Data(Bed.search(Bed.searchHit(999, "Ganz anderer Name", year: 2001)).utf8)
            )
        }
        let bed = try Bed.make(router)
        let card = try identity("Ganz anderer Name", id: 424_242)

        let first = await bed.loader.posterURL(card)
        let second = await bed.loader.posterURL(card)

        #expect(first == nil)
        #expect(second == Bed.posterURL(999))
        #expect(bed.router.paths == ["/3/movie/424242", "/3/search/movie", "/3/search/movie"])
    }

    /// Die Karte liest weiter unter ihrer eigenen Identität: Der Anzeige-Schlüssel behält die
    /// Kennung, der Lader findet den Rückfall trotzdem.
    @Test func aRejectedIDStillShowsUnderItsOwnDisplayKey() async throws {
        let bed = try Bed.make(router())
        let card = try identity("Ganz anderer Name", id: 424_242)
        _ = await bed.loader.posterURL(card)

        #expect(card.displayKey != card.droppingProviderID.displayKey)
        #expect(await bed.loader.cachedDetails(card)?.posterURL == Bed.posterURL(999))
    }

    /// Die kanalbasierten Leser bekommen den Zwilling mit der passenden Kennung — und
    /// bei einer Kennung ohne eigene Zeile nichts.
    @Test func cachedDetailsReturnsTheExactTwin() async throws {
        let router = TMDBRoutedTransport()
        router.respond("/3/movie/1", json: Bed.detail(1, "Der Zwilling"))
        router.respond("/3/movie/2", json: Bed.detail(2, "Der Zwilling"))
        let bed = try Bed.make(router)
        _ = await bed.loader.posterURL(try identity("Der Zwilling", id: 1))
        _ = await bed.loader.posterURL(try identity("Der Zwilling", id: 2))

        #expect(await bed.loader.cachedDetails(try identity("Der Zwilling", id: 1))?.tmdbID == 1)
        #expect(await bed.loader.cachedDetails(try identity("Der Zwilling", id: 2))?.tmdbID == 2)
        #expect(await bed.loader.cachedDetails(try identity("Der Zwilling", id: 3)) == nil)
    }

    /// Das Szenenbild läuft über denselben Kennungsweg wie das Poster — mit **einem** Abruf,
    /// denn der Kurzabruf trägt das Szenenbild schon.
    @Test func backdropsUseTheIDPath() async throws {
        let bed = try Bed.make(router())
        let card = try identity("DE - Matrix 4K Remux", id: 603)

        let backdrop = await bed.loader.backdropURL(card)

        #expect(backdrop == Bed.backdropURL(603))
        #expect(bed.router.paths == ["/3/movie/603"])
        #expect(await bed.loader.identitiesWithBackdrop([card]) == [card])
        #expect(await bed.loader.identitiesWithBackdrop([try identity("DE - Matrix 4K Remux", id: 604)]).isEmpty)
    }

    /// Früher „aTheTVDBNumberNeverBecomesTheProviderID" (Invariante I1): Es gibt keine fremde Nummer
    /// mehr, die verwechselt werden könnte. Geblieben ist die Aussage über die Kennung: Die Zeile trägt
    /// genau die Anbieter-Kennung als Nummer, und `droppingProviderID` entfernt sie.
    @Test func theProviderIDIsTheRowNumber() async throws {
        let bed = try Bed.make(router())
        let card = try identity("DE - Matrix 4K Remux", id: 603)
        _ = await bed.loader.posterURL(card)

        let details = await bed.loader.cachedDetails(card)

        #expect(details?.tmdbID == 603)
        #expect(card.providerTMDBID == 603)
        #expect(card.droppingProviderID.providerTMDBID == nil)
    }
}
