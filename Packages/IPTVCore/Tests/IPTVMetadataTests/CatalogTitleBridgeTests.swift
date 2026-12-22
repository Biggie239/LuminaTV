import Foundation
import IPTVModels
import IPTVSync
import Testing
@testable import IPTVMetadata

/// B-753 Schritt ②, **der Weg von Ende zu Ende**: Was die Detailseite ablegt, findet die Kachel
/// wieder — ohne eigene Suche.
///
/// Seit B-902 PR 4a läuft die Kachel über TMDB. Die Detailseite hängt bis PR 5 noch am alten Weg;
/// ihren Platz nimmt hier `TMDBLookup` mit Panel-Titel und Panel-Jahr ein — derselbe Schreibweg, den
/// die Detailseite danach geht (`detailTitle`, `year`, `requiresFullDetails`).
///
/// Die Einzelteile prüfen `TMDBTitleStoreTests` (Speicher) und die `TitleSanitizer`-Tests
/// (Schlüsselformat). Hier läuft die Kette, an der der Fehler hing: Detailseite mit Panel-Titel UND
/// Panel-Jahr legt ab, die Kachel fragt mit dem rohen Katalognamen und **ohne Panel-Jahr** — früher
/// zwei verschiedene Schlüssel, und die Kachel suchte selbst weiter.
///
/// „Ohne Panel-Jahr" heißt nicht „ohne Jahr": Trägt der Rohtitel ein Klammer-Jahr, zieht
/// `TitleSanitizer.yearHint` es heraus. Genau darauf beruht der Serien-Fall weiter unten. Fehlt
/// es aber, sucht die Kachel jahrlos — und trifft bei Neuverfilmungen die falsche Fassung.
@Suite struct CatalogTitleBridgeTests {
    private typealias Bed = TMDBLoaderBed

    /// Der rohe Katalogname trägt Anbieter-Zusätze und **kein Klammer-Jahr** — damit liefert
    /// auch `TitleSanitizer.yearHint` keines, und der Kachel-Schlüssel bleibt jahrlos, während
    /// die Detailseite das Panel-Jahr kennt. Genau so laufen die Schlüssel auseinander.
    private static let katalogName = "|DE| The Matrix 4K"

    private func filmRouter() -> TMDBRoutedTransport {
        Bed.movieRouter(169, "The Matrix")
    }

    private func seriesRouter() -> TMDBRoutedTransport {
        let router = TMDBRoutedTransport()
        router.respond("/3/search/tv", json: Bed.search(Bed.searchHit(81_189, "Breaking Bad", type: .tv, year: 2008)))
        router.respond("/3/tv/81189", json: Bed.detail(81_189, "Breaking Bad", type: .tv, year: 2008))
        return router
    }

    /// Die Detailseite von ab 5a-4: Katalogzeile + Panel-Titel + Panel-Jahr, volle Details.
    private func detailVisit(
        _ router: TMDBRoutedTransport, store: TMDBTitleStore, catalogName: String,
        panel: (title: String?, year: Int?), mediaType: TitleMediaType
    ) async throws {
        let identity = try #require(EnrichmentIdentity(title: catalogName, mediaType: mediaType))
        let lookup = TMDBLookup(access: Bed.access(router), store: store)
        let result = try await lookup.resolve(identity, detailTitle: panel.title, year: panel.year, requiresFullDetails: true)
        #expect(result.details != nil)
    }

    private func card(_ router: TMDBRoutedTransport, store: TMDBTitleStore) -> CardArtworkLoader {
        CardArtworkLoader(store: store, makeAccess: { Bed.access(router) })
    }

    /// **Der Kern von Schritt ②.** Nach dem Detail-Besuch findet die Kachel den Film unter ihrem
    /// eigenen Namen — ohne einen zweiten Netzabruf, und damit ohne die jahrlose Suche, die bei
    /// Neuverfilmungen die falsche Fassung erwischt. (Jahrlos ist sie hier, weil der Rohtitel
    /// kein Klammer-Jahr trägt, aus dem `yearHint` eines ziehen könnte.)
    @Test func nachDemDetailBesuchFindetDieKachelDenFilmOhneEigeneSuche() async throws {
        let (store, _) = try TMDBStoreFixture.makeStore()
        let router = filmRouter()

        try await detailVisit(
            router, store: store, catalogName: Self.katalogName,
            panel: ("The Matrix", 1999), mediaType: .movie
        )
        #expect(router.count(prefix: "/3/search") == 1, "Die Detailseite sucht einmal.")

        // Jetzt die Kachel — sie kennt nur den rohen Katalognamen, der hier kein Jahr hergibt.
        let poster = await card(router, store: store).posterURL(title: Self.katalogName, mediaType: .movie)

        #expect(poster == Bed.posterURL(169))
        #expect(router.count(prefix: "/3/search") == 1, "Kein zweiter Netzabruf — der Zweitname trägt.")
    }

    /// Ohne den Katalognamen bleibt es beim alten Verhalten: Die Kachel sucht selbst. Der Test
    /// hält fest, dass genau DAS der Unterschied ist — und nicht etwa eine andere Änderung. Die
    /// Detailseite kannte hier nur den Panel-Namen; der Katalogname der Kachel ist ein anderer
    /// (nicht nur ein Anbieter-Zusatz, den die Bereinigung entfernt) und steht deshalb in keiner
    /// Spalte der Zeile.
    @Test func ohneKatalognamenSuchtDieKachelWeiterhinSelbst() async throws {
        let (store, _) = try TMDBStoreFixture.makeStore()
        let router = filmRouter()

        try await detailVisit(
            router, store: store, catalogName: "The Matrix",
            panel: (nil, 1999), mediaType: .movie
        )
        _ = await card(router, store: store).posterURL(title: "Die Matrix", mediaType: .movie)

        #expect(router.count(prefix: "/3/search") == 2, "Zwei Suchen — genau der Zustand vor Schritt ②.")
    }

    /// **Serien laufen über einen anderen Weg** (Staffeln, eigene Medienart) — und deshalb wäre der
    /// Fix ohne diesen Test still auf Filme beschränkt geblieben. Genau das war der Fehler in der
    /// ersten Fassung von Schritt ②.
    ///
    /// Bei Serien laufen die Schlüssel über den TITEL auseinander, nicht über das Jahr: Die
    /// Detailseite nimmt den Panel-Namen, die Kachel den rohen Katalognamen — und trägt der ein
    /// Klammer-Jahr, das der Panel-Name nicht hat, sind es zwei Schlüssel.
    @Test func auchBeiSerienFindetDieKachelDenTitelOhneEigeneSuche() async throws {
        let (store, _) = try TMDBStoreFixture.makeStore()
        let router = seriesRouter()
        let katalogName = "|DE| Breaking Bad (2008)"

        // Der Panel-Name ohne Jahr — genau die Lage, in der die Schlüssel auseinanderlaufen.
        try await detailVisit(
            router, store: store, catalogName: katalogName,
            panel: ("Breaking Bad", nil), mediaType: .tv
        )
        #expect(router.count(prefix: "/3/search") == 1, "Die Detailseite sucht einmal.")

        let poster = await card(router, store: store).posterURL(title: katalogName, mediaType: .tv)

        #expect(poster == Bed.posterURL(81_189))
        #expect(router.count(prefix: "/3/search") == 1, "Kein zweiter Netzabruf — auch bei Serien.")
    }

    /// Trägt der Katalogname dasselbe Jahr wie das Panel, fallen beide Schlüssel zusammen und
    /// es gibt nichts zu hinterlegen. Auch dann muss die Kachel den Film finden — der Zweitname
    /// darf keine Voraussetzung für den Normalfall werden.
    @Test func beiGleichemSchluesselBleibtAllesWieBisher() async throws {
        let (store, _) = try TMDBStoreFixture.makeStore()
        let router = filmRouter()
        let nameMitJahr = "The Matrix (1999)"

        try await detailVisit(
            router, store: store, catalogName: nameMitJahr,
            panel: ("The Matrix", 1999), mediaType: .movie
        )
        let poster = await card(router, store: store).posterURL(title: nameMitJahr, mediaType: .movie)

        #expect(poster == Bed.posterURL(169))
        #expect(router.count(prefix: "/3/search") == 1)
    }
}
