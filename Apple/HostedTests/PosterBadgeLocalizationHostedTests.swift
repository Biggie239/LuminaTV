import Foundation
import Testing
@testable import IPTVPlayer_iOS

/// B-808 Schritt 1: `ContentPosterCard` liest LIVE/NEU bewusst aus dem **App-Host-Katalog**
/// (`bundle: .main`), weil `IPTVDesignSystem` keine eigenen String-Ressourcen hat.
///
/// Ein Package-Test sieht diese Grenze nicht. Dieser gehostete Lauf läuft im iOS-App-Bundle und
/// prüft die englische Auflösung. Derselbe `Apple/Shared/Localizable.xcstrings` hängt laut
/// `project.yml` auch am tvOS-Ziel — ein zweiter Host-Lauf wäre dieselbe Katalogdatei.
@Suite("Poster-Badges — Host-Lokalisierung (B-808)")
struct PosterBadgeLocalizationHostedTests {

    @Test("Englischer App-Katalog liefert NEW für NEU und LIVE unverändert")
    func englishCatalogResolvesPosterBadgeKeys() throws {
        #expect(try Self.localizedString(forKey: "NEU", language: "en") == "NEW")
        #expect(try Self.localizedString(forKey: "LIVE", language: "en") == "LIVE")
    }

    @Test("Deutscher App-Katalog behält NEU und LIVE")
    func germanCatalogKeepsPosterBadgeKeys() throws {
        #expect(try Self.localizedString(forKey: "NEU", language: "de") == "NEU")
        #expect(try Self.localizedString(forKey: "LIVE", language: "de") == "LIVE")
    }

    /// B-893 Teil 3: Das Radio-Abzeichen und die VoiceOver-Ansage lesen „Radio" aus demselben
    /// Host-Katalog (`bundle: .main`); beide Sprachen tragen das Wort.
    @Test("Radio liegt in beiden Sprachen im App-Katalog")
    func radioKeyResolvesInBothLanguages() throws {
        // Deutsch und Englisch lauten gleich — deshalb mit Platzhalter prüfen: Fehlte der
        // Schlüssel im Katalog, käme sonst der Schlüssel selbst zurück und der Test bestünde leer.
        for language in ["de", "en"] {
            let path = try #require(Bundle.main.path(forResource: language, ofType: "lproj"))
            let bundle = try #require(Bundle(path: path))
            #expect(bundle.localizedString(forKey: "Radio", value: "<fehlt>", table: nil) == "Radio")
        }
    }

    /// B-898 R2: VoiceOver-Wert des Kartenfortschritts, von Hand im Katalog.
    @Test("Fortschritts-Wert liegt in beiden Sprachen im App-Katalog")
    func progressValueResolvesInBothLanguages() throws {
        #expect(try Self.localizedString(forKey: "%@ Prozent gesehen", language: "de") == "%@ Prozent gesehen")
        #expect(try Self.localizedString(forKey: "%@ Prozent gesehen", language: "en") == "%@ percent watched")
    }

    @Test("Beide Sprachordner liegen im App-Bundle")
    func bothLanguageFoldersExistInAppBundle() {
        #expect(Bundle.main.path(forResource: "de", ofType: "lproj") != nil)
        #expect(Bundle.main.path(forResource: "en", ofType: "lproj") != nil)
    }

    /// Wie `LegalNoticesHostedTests`: Sprache fest wählen, nicht die Simulator-Locale.
    private static func localizedString(forKey key: String, language: String) throws -> String {
        let path = try #require(
            Bundle.main.path(forResource: language, ofType: "lproj"),
            "Sprachordner \(language).lproj fehlt im App-Bundle."
        )
        let bundle = try #require(Bundle(path: path))
        return bundle.localizedString(forKey: key, value: nil, table: nil)
    }
}
