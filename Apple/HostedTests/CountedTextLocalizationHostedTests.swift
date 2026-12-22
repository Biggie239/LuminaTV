import Foundation
import Testing
@testable import IPTVPlayer_iOS

/// B-843: Die Plural-Formen entstehen erst beim Kompilieren des Katalogs im App-Bundle. Ein
/// Package-Test sieht sie nicht, deshalb läuft die Prüfung hier gegen das echte Bundle.
@Suite("Zählwörter — Einzahl und Mehrzahl (B-843)")
struct CountedTextLocalizationHostedTests {
    private static let german = Locale(identifier: "de_DE")
    private static let english = Locale(identifier: "en_US")

    @Test("Deutsch und Englisch wählen je nach Zahl die richtige Form")
    func pluralFormFollowsCount() throws {
        let german = try Self.bundle("de")
        let english = try Self.bundle("en")

        #expect(CountedText.entries.localized(1, bundle: german, locale: Self.german) == "1 Eintrag")
        #expect(CountedText.entries.localized(2, bundle: german, locale: Self.german) == "2 Einträge")
        #expect(CountedText.entries.localized(0, bundle: german, locale: Self.german) == "0 Einträge")
        #expect(CountedText.entries.localized(1, bundle: english, locale: Self.english) == "1 item")
        #expect(CountedText.entries.localized(2, bundle: english, locale: Self.english) == "2 items")
        #expect(
            CountedText.downloadRejected.localized(1, bundle: german, locale: Self.german)
                == "1 Folge konnte nicht vorgemerkt werden."
        )
    }

    @Test("Große Zahlen behalten die Tausendertrennung der Sprache")
    func largeCountsAreGrouped() throws {
        #expect(
            CountedText.channels.localized(12_345, bundle: try Self.bundle("de"), locale: Self.german)
                == "12.345 Kanäle"
        )
        #expect(
            CountedText.channels.localized(12_345, bundle: try Self.bundle("en"), locale: Self.english)
                == "12,345 channels"
        )
    }

    @Test("Jeder Zähltext löst in beiden Sprachen auf, ohne Formatzeichen im Ergebnis")
    func everyCaseResolves() throws {
        let languages = [("de", Self.german), ("en", Self.english)]
        for (language, locale) in languages {
            let bundle = try Self.bundle(language)
            for text in CountedText.allCases {
                for count in [1, 2] {
                    let resolved = text.localized(count, bundle: bundle, locale: locale)
                    #expect(resolved.contains(String(count)), "\(text) \(language) \(count): \(resolved)")
                    #expect(!resolved.contains("%"), "\(text) \(language) \(count): \(resolved)")
                }
            }
        }
    }

    /// Wie `PosterBadgeLocalizationHostedTests`: Sprache fest wählen, nicht die Simulator-Locale.
    private static func bundle(_ language: String) throws -> Bundle {
        let path = try #require(Bundle.main.path(forResource: language, ofType: "lproj"))
        return try #require(Bundle(path: path))
    }
}
