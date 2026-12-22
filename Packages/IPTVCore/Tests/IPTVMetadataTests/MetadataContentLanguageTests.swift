import Foundation
import Testing
@testable import IPTVMetadata

@Suite("Inhaltssprache")
struct MetadataContentLanguageTests {
    @Test(arguments: ["de", "de-DE", "de-AT", "de-CH"])
    func germanSystemLanguagesUseGerman(languageIdentifier: String) {
        let locale = Locale(identifier: languageIdentifier)
        #expect(MetadataContentLanguage.preferred(for: locale) == .german)
    }

    @Test(arguments: ["en", "en-GB", "fr-FR", "es-ES", "ja-JP"])
    func allOtherSystemLanguagesUseEnglish(languageIdentifier: String) {
        let locale = Locale(identifier: languageIdentifier)
        #expect(MetadataContentLanguage.preferred(for: locale) == .english)
    }

    @Test func resolvedAppLocalizationTakesPrecedenceOverSystemFallback() {
        #expect(
            MetadataContentLanguage.preferred(
                resolvedLocalization: "de", fallbackSystemLocale: Locale(identifier: "fr-FR")
            ) == .german
        )
        #expect(
            MetadataContentLanguage.preferred(
                resolvedLocalization: "en", fallbackSystemLocale: Locale(identifier: "de-DE")
            ) == .english
        )
        #expect(
            MetadataContentLanguage.preferred(
                resolvedLocalization: nil, fallbackSystemLocale: Locale(identifier: "de-AT")
            ) == .german
        )
    }
}
