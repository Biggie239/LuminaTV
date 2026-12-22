import Foundation
import Testing
import IPTVModels
@testable import IPTVMetadata

/// Suchsprache der Zweitsuche (B-923): Positivliste, Ländercodes, bewusst offene Kürzel.
@Suite struct TMDBSearchLanguageTests {
    private func code(_ title: String, device: MetadataContentLanguage = .english) -> String? {
        TMDBSearchLanguage(prefixOf: title, otherThan: device)?.code
    }

    @Test(arguments: [
        ("DE", "de"), ("FR", "fr"), ("ES", "es"), ("IT", "it"), ("TR", "tr"), ("AR", "ar"),
        ("NL", "nl"), ("PL", "pl"), ("RU", "ru"), ("PT", "pt"), ("NO", "no"), ("FI", "fi"),
        ("HU", "hu"), ("RO", "ro"), ("BG", "bg"), ("HR", "hr"), ("SR", "sr"), ("IS", "is"),
    ])
    func positivlisteIstZugeordnet(kuerzel: String, erwartet: String) {
        #expect(code("\(kuerzel) - Titel") == erwartet)
    }

    @Test(arguments: [
        ("SE", "sv"), ("SWE", "sv"), ("DK", "da"), ("GR", "el"), ("CZ", "cs"),
        ("AL", "sq"), ("ALB", "sq"), ("RS", "sr"), ("LAT", "es"),
    ])
    func laendercodesMitEindeutigerSprache(kuerzel: String, erwartet: String) {
        #expect(code("\(kuerzel) - Titel") == erwartet)
    }

    @Test(arguments: ["CA - Titel", "BE - Titel", "AFR - Titel", "NF - Titel", "Titel", "UK - Titel"])
    func mehrdeutigeOderUnbekannteKuerzelSindNil(titel: String) {
        #expect(code(titel) == nil)
    }

    @Test func geraetespracheIstKeineZweitsuche() {
        #expect(code("EN - Titel", device: .english) == nil)
        #expect(code("US - Titel", device: .english) == nil)
        #expect(code("GER - Titel", device: .german) == nil)
        #expect(code("DE - Titel", device: .german) == nil)
        #expect(code("DE - Titel", device: .english) == "de")
        #expect(code("EN - Titel", device: .german) == "en")
    }

    @Test func kompositumMitEinerSpracheZaehlt() {
        #expect(code("4K-DE - Titel") == "de")
        #expect(code("DE-EN - Titel") == nil)
    }

    /// Die Zweitsuche ersetzt die Sprache nur für die Suche; alle anderen Abrufe behalten die Client-Sprache.
    @Test func searchWithALanguageOverrideSendsThatLanguageOnly() async throws {
        let router = TMDBRoutedTransport()
        router.respond("/3/search/movie", json: #"{"results":[]}"#)
        router.respond("/3/movie/603", data: try tmdbFixture("tmdb2-movie-partial"))
        let tmdb = TMDBClient(apiKey: tmdbTestKey, transport: router.transport, language: .english)
        let turkish = try #require(TMDBSearchLanguage(prefixOf: "TR - Titel", otherThan: .english))

        _ = try await tmdb.search(title: "Titel", mediaType: .movie, year: nil, language: turkish)
        _ = try await tmdb.search(title: "Titel", mediaType: .movie, year: nil)
        _ = try await tmdb.details(id: 603, mediaType: .movie)

        #expect(router.urls.map { $0.tmdbQuery["language"] } == ["tr", "en-US", "en-US"])
    }
}
