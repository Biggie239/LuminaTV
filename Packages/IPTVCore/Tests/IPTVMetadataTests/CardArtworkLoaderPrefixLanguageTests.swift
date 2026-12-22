import Foundation
import Testing
import IPTVModels
@testable import IPTVMetadata

/// Lader und Zweitsuche (B-923): Ein bestätigter Doppel-Fehltreffer wird einmal gemerkt, eine
/// gescheiterte Zweitsuche nie. Das Präfix ist Türkisch — fremd für jedes Testgerät.
@Suite struct CardArtworkLoaderPrefixLanguageTests {
    private typealias Bed = TMDBLoaderBed

    private func router(secondSearch: @escaping @Sendable () throws -> TMDBTransport.Response) -> TMDBRoutedTransport {
        let router = TMDBRoutedTransport()
        router.route("/3/search/movie") { url in
            if url.tmdbQuery["language"] == "tr" { return try secondSearch() }
            return TMDBTransport.Response(statusCode: 200, data: Data(Bed.emptySearch.utf8), retryAfter: nil)
        }
        return router
    }

    @Test func aConfirmedDoubleMissIsRememberedOnce() async throws {
        let router = router { TMDBTransport.Response(statusCode: 200, data: Data(Bed.emptySearch.utf8), retryAfter: nil) }
        let bed = try Bed.make(router)
        let start = Date()

        let first = await bed.loader.posterURL(title: "TR - Bilinmeyen Film", mediaType: .movie, now: start)
        let second = await bed.loader.posterURL(title: "TR - Bilinmeyen Film", mediaType: .movie, now: start.addingTimeInterval(5))

        #expect(first == nil && second == nil)
        #expect(router.urls.count == 2, "Erst- und Zweitsuche genau einmal, danach das Fehltreffer-Memo.")
    }

    @Test func aFailedSecondSearchIsNotRememberedAsAMiss() async throws {
        let router = router { throw URLError(.notConnectedToInternet) }
        let bed = try Bed.make(router)
        let start = Date()

        _ = await bed.loader.posterURL(title: "TR - Bilinmeyen Film", mediaType: .movie, now: start)
        let afterFirst = router.urls.count
        _ = await bed.loader.posterURL(title: "TR - Bilinmeyen Film", mediaType: .movie, now: start.addingTimeInterval(5))

        #expect(afterFirst == 2)
        #expect(router.urls.count > afterFirst, "Der Fehler ist kein Fehltreffer: der nächste Besuch fragt erneut.")
    }
}
