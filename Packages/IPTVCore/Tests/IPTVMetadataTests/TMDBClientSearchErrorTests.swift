import Foundation
import Testing
import IPTVModels
@testable import IPTVMetadata

/// Ein 404 der **Suche** ist ein Dienstfehler, kein Werk-Fehltreffer (B-923); ein
/// Werk-Abruf bleibt bei `notFound`. Gilt für HTTP 404 und den Statuscode 34 im Fehler-Envelope,
/// auch mit Suchsprache.
@Suite struct TMDBClientSearchErrorTests {
    @Test(arguments: [
        (404, #"{"status_code":34,"success":false}"#), (200, #"{"status_code":34,"success":false}"#),
    ])
    func aSearch404IsABadResponseNotANotFound(_ status: Int, _ body: String) async throws {
        let router = TMDBRoutedTransport()
        router.respond("/3/", status: status, json: body)
        let client = TMDBClient(apiKey: tmdbTestKey, transport: router.transport, language: .english)
        let german = TMDBSearchLanguage(prefixOf: "DE - X", otherThan: .english)

        await #expect(throws: TMDBError.badResponse) {
            try await client.search(title: "X", mediaType: .movie, year: nil)
        }
        await #expect(throws: TMDBError.badResponse) {
            try await client.search(title: "X", mediaType: .tv, year: nil, language: german)
        }
        await #expect(throws: TMDBError.notFound) { try await client.details(id: 603, mediaType: .movie) }
        await #expect(throws: TMDBError.notFound) { try await client.fullDetails(id: 603, mediaType: .movie) }
    }
}
