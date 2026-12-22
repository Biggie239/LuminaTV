import Foundation
import Testing
@testable import IPTVDesignSystem

@Suite("ArtworkPresentation — Einstellung (B-882)")
struct ArtworkPresentationTests {
    private func makeDefaults() -> UserDefaults {
        let name = "ArtworkPresentationTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: name)!
        defaults.removePersistentDomain(forName: name)
        return defaults
    }

    @Test func keyIsPinnedAndNotALegacyTMDBKey() {
        #expect(ArtworkPresentation.key == "artworkPresentationStyle")
        #expect(ArtworkPresentation.detailKey == "artworkPresentationDetailStyle")
        #expect(ArtworkPresentation.Area.stage.key == ArtworkPresentation.key)
        #expect(ArtworkPresentation.Area.detail.key == ArtworkPresentation.detailKey)
        // Gegenseite: `LegacyTMDBKeychain.legacyDefaultsKeys` (IPTVMetadata, hier nicht importierbar)
        let legacy = [
            "tmdbEnrichmentEnabled", "tmdbArtworkEnrichmentEnabled", "tmdbInformationEnrichmentEnabled",
            "tmdbCreditsEnrichmentEnabled", "tmdbCredentialGeneration", "tmdbVendFetchedAt", "tmdbVendExpiresIn"
        ]
        #expect(!legacy.contains(ArtworkPresentation.key))
    }

    /// Seit B-882 PR 6 bietet der Build die Wahl an.
    @Test func gateIsOnInThisBuild() {
        #expect(ArtworkPresentation.isOfferedInThisBuild)
    }

    /// Die Auswertung ohne „Automatisch“ (fester Kontext) — dieselbe wie vor B-898 R3b.
    private func style(_ raw: String?, offered: Bool = true) -> ArtworkPresentationStyle {
        ArtworkPresentation.style(raw: raw, context: .fixed, offered: offered)
    }

    @Test func gateOffAlwaysYieldsBackdropWhateverIsStored() {
        let defaults = makeDefaults()
        defaults.set("poster", forKey: ArtworkPresentation.key)
        #expect(style(defaults.string(forKey: ArtworkPresentation.key), offered: false) == .backdrop)
        // Der Build-Schalter ist an: Die gespeicherte Wahl wirkt.
        #expect(ArtworkPresentation.style(raw: defaults.string(forKey: ArtworkPresentation.key), context: .fixed) == .poster)
        #expect(style(nil, offered: false) == .backdrop)
    }

    @Test
    func unsetValueFallsBackToComputedDefault() {
        let defaults = makeDefaults()
        // B-902 (F8): Die Vorgabe ist immer Plakat, unabhängig von der Anreicherung.
        #expect(style(defaults.string(forKey: ArtworkPresentation.key)) == .poster)
    }

    @Test
    func invalidValueFallsBackToComputedDefault() {
        let defaults = makeDefaults()
        defaults.set("kino", forKey: ArtworkPresentation.key)
        // B-902 (F8): Die Vorgabe ist immer Plakat, unabhängig von der Anreicherung.
        #expect(style(defaults.string(forKey: ArtworkPresentation.key)) == .poster)
        defaults.set(42, forKey: ArtworkPresentation.key)
        #expect(style(defaults.string(forKey: ArtworkPresentation.key)) == .poster)
    }

    @Test
    func validStoredValueWinsOverTheDefault() {
        let defaults = makeDefaults()
        for style in ArtworkPresentationStyle.allCases {
            defaults.set(style.rawValue, forKey: ArtworkPresentation.key)
            #expect(self.style(defaults.string(forKey: ArtworkPresentation.key)) == style)
        }
    }

    /// Startseite und Detailseite sind getrennt wählbar (Nutzerentscheid 2026-11-14); ohne eigene
    /// Wahl folgen beide derselben Regel.
    @Test
    func stageAndDetailAreChosenIndependently() {
        let defaults = makeDefaults()
        for area in ArtworkPresentation.Area.allCases {
            #expect(style(defaults.string(forKey: area.key)) == .poster)
        }
        defaults.set("poster", forKey: ArtworkPresentation.key)
        defaults.set("backdrop", forKey: ArtworkPresentation.detailKey)
        #expect(style(defaults.string(forKey: ArtworkPresentation.Area.stage.key)) == .poster)
        #expect(style(defaults.string(forKey: ArtworkPresentation.Area.detail.key)) == .backdrop)
    }

    /// B-902 (Nutzerentscheid F8): Update ohne eigene Wahl zeigt weiter Plakat, auch bei eingeschalteter
    /// Anreicherung (TMDB ab Werk) — ohne „Automatisch“ bleibt die Vorgabe „Plakat“.
    @Test func withoutOwnChoiceEnrichmentStillYieldsPoster() {
        #expect(style(nil) == .poster)
        #expect(ArtworkPresentation.style(raw: nil, context: .fixed) == .poster)
    }

    @Test func rawValuesArePinned() {
        #expect(ArtworkPresentationStyle.poster.rawValue == "poster")
        #expect(ArtworkPresentationStyle.backdrop.rawValue == "backdrop")
    }
}
