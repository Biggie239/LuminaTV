import Testing
@testable import IPTVModels

/// B-810: Produktbegriff der bevorzugten Tonspur-Sprache — Werkseinstellung und Rohwert.
@Suite struct PreferredAudioLanguageTests {
    @Test func werkseinstellungIstVorgabe() {
        #expect(PreferredAudioLanguage.default == .automatic)
    }

    @Test func unbekannterRohwertErgibtNil() {
        #expect(PreferredAudioLanguage(rawValue: "xx") == nil)
    }

    @Test func vorgabeStehtVorn() {
        #expect(PreferredAudioLanguage.allCases.first == .automatic)
    }
}
