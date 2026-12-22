import Testing
@testable import IPTVModels

/// B-996: Kurztitel der Reihe „Weiterschauen“.
@Suite struct TitleSanitizerShortTitleTests {
    @Test(arguments: [
        ("SD/CAM - The Hunger Games: Sunrise on the Reaping (2026)", "The Hunger Games: Sunrise on the Reaping"),
        ("Oppenheimer (2023)", "Oppenheimer"),
        ("CAM | Normal (2026)", "Normal"),
        ("HD - Normal (2026)", "Normal"),
        ("DE/CAM - Normal", "Normal"),
        ("DE - SD/CAM - Normal (2026)", "Normal"),
        ("SD/CAM - DE - Normal (2026)", "Normal"),
        ("HD - DE - SD/CAM - Normal (2026)", "Normal"),
        ("[4K] SD/CAM - Normal", "Normal"),
        ("4K-DE - Avatar (2009)", "Avatar"),
        ("Elle 4K (2026) (CA)", "Elle"),
        ("The Wire (2002-2008)", "The Wire"),
    ])
    func dropsProviderAdditions(raw: String, expected: String) {
        #expect(TitleSanitizer.shortTitle(raw) == expected)
        #expect(TitleSanitizer.shortTitle(expected) == expected)
    }

    /// Was zum Namen gehört, bleibt; ein leerer Titel entsteht nie.
    @Test(arguments: [
        ("Blade Runner 2049", "Blade Runner 2049"),
        ("2012 (2009)", "2012"),
        ("CAM", "CAM"),
        ("CAM (2018)", "CAM"),
        ("TS Spivet", "TS Spivet"),
        ("AC/DC - Live", "AC/DC - Live"),
        ("Face/Off", "Face/Off"),
        ("WALL-E - Der Letzte", "WALL-E - Der Letzte"),
        ("DE - IT - Kapitel 2", "IT - Kapitel 2"),
        ("(2026)", "(2026)"),
        ("(2007-2009)", "(2007-2009)"),
        ("", ""),
    ])
    func keepsTheName(raw: String, expected: String) {
        #expect(TitleSanitizer.shortTitle(raw) == expected)
    }

    /// Der Katalogtitel ist gespeichert und sortiert; er bleibt von dieser Regel unberührt.
    @Test func theCatalogTitleKeepsYearAndQuality() {
        #expect(TitleSanitizer.displayTitle("Oppenheimer 4K (2023)") == "Oppenheimer 4K (2023)")
    }

    /// B-996: Im Katalog fallen nur die Aufnahme-Kürzel; Jahr und Qualität unterscheiden dort Fassungen.
    @Test(arguments: [
        ("SD/CAM - Testfilm (2026)", "Testfilm (2026)"),
        ("CAM | Testfilm 4K (2026)", "Testfilm 4K (2026)"),
        ("DE - SD/CAM - Testfilm (2026)", "Testfilm (2026)"),
        ("SD/CAM - DE | Testfilm (2026) (US)", "Testfilm (2026)"),
        ("HD - Testfilm (2026)", "Testfilm HD (2026)"),
        ("HD - DE - SD/CAM - Testfilm (2026)", "Testfilm HD (2026)"),
        ("SD/CAM - HD - DE | Testfilm", "Testfilm HD"),
        ("DE|Testfilm (2026)", "Testfilm (2026)"),
        ("4K/DE - Testfilm", "Testfilm 4K"),
        ("4K-DE - Testfilm (2026)", "Testfilm 4K (2026)"),
        ("SD/CAM", "SD/CAM"),
        ("AC/DC - Live", "AC/DC - Live"),
        ("CAM (2018)", "CAM (2018)"),
        ("TS Spivet", "TS Spivet"),
    ])
    func theCatalogTitleDropsOnlyReleaseTags(raw: String, expected: String) {
        #expect(TitleSanitizer.displayTitle(raw) == expected)
        #expect(TitleSanitizer.displayTitle(expected) == expected)
        #expect(TitleSanitizer.catalogTitle(raw, isLive: true) == raw)
    }

    /// Nur ein Sprach-Tag fällt: Das zweite Kürzel kann zum Namen gehören.
    @Test func theCatalogTitleDropsOnlyOneLanguageTag() {
        #expect(TitleSanitizer.displayTitle("DE - IT - Kapitel 2") == "IT - Kapitel 2")
    }

    /// Suchtitel und Titel-Kennung tragen eine eigene Version; diese Regel ändert sie nicht.
    @Test func searchAndIdentityStayUntouched() {
        #expect(TitleSanitizer.cleaned("SD/CAM - Testfilm (2026)") == "SD/CAM - Testfilm")
    }
}
