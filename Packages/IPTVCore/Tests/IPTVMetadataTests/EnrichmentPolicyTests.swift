import Foundation
import IPTVSync
import Testing
@testable import IPTVMetadata

@Suite struct EnrichmentPolicyTests {
    struct GroupCombination: Sendable, CustomTestStringConvertible {
        let artwork: Bool
        let information: Bool
        let credits: Bool

        var testDescription: String {
            "artwork=\(artwork), information=\(information), credits=\(credits)"
        }
    }

    static let allGroupCombinations = [false, true].flatMap { artwork in
        [false, true].flatMap { information in
            [false, true].map { credits in
                GroupCombination(artwork: artwork, information: information, credits: credits)
            }
        }
    }

    @Test(arguments: [
        EnrichmentPolicy(
            enrichmentEnabled: false, artworkEnabled: true,
            informationEnabled: true, creditsEnabled: true
        ),
        EnrichmentPolicy(
            enrichmentEnabled: true, artworkEnabled: false,
            informationEnabled: false, creditsEnabled: false
        )
    ])
    func policyBlocksNetworkWhenGlobalSwitchOrEveryGroupIsOff(_ policy: EnrichmentPolicy) {
        #expect(!policy.allowsNetworkRequests)
    }

    @Test func policyExposesEachEffectiveGroupIndependently() {
        let policy = EnrichmentPolicy(
            enrichmentEnabled: true,
            artworkEnabled: true,
            informationEnabled: false,
            creditsEnabled: true
        )

        #expect(policy.allowsArtwork)
        #expect(!policy.allowsInformation)
        #expect(policy.allowsCredits)
        #expect(policy.allowsNetworkRequests)
    }

    @Test func providerCastParserTrimsAndDropsEmptyNames() {
        let cast = ProviderCastParser.members(from: " Alice , ,Bob, Carol ")

        #expect(cast.map(\.name) == ["Alice", "Bob", "Carol"])
        #expect(cast.allSatisfy { $0.character == nil && $0.profileURL == nil })
    }

    @Test(arguments: allGroupCombinations)
    func everyGroupCombinationHasMatchingGates(_ combination: GroupCombination) {
        let policy = EnrichmentPolicy(
            enrichmentEnabled: true,
            artworkEnabled: combination.artwork,
            informationEnabled: combination.information,
            creditsEnabled: combination.credits
        )

        #expect(policy.allowsArtwork == combination.artwork)
        #expect(policy.allowsInformation == combination.information)
        #expect(policy.allowsCredits == combination.credits)
        #expect(policy.allowsBasicDetails == (combination.artwork || combination.information))
        #expect(policy.allowsRichDetails == (combination.information || combination.credits))
        #expect(policy.allowsNetworkRequests == (combination.artwork || combination.information || combination.credits))
    }

    @Test(arguments: allGroupCombinations)
    func disabledGlobalSwitchBlocksEveryCombination(_ combination: GroupCombination) {
        let policy = EnrichmentPolicy(
            enrichmentEnabled: false,
            artworkEnabled: combination.artwork,
            informationEnabled: combination.information,
            creditsEnabled: combination.credits
        )

        #expect(!policy.allowsNetworkRequests)
        #expect(!policy.allowsBasicDetails)
        #expect(!policy.allowsRichDetails)
        #expect(!policy.allowsArtwork)
        #expect(!policy.allowsInformation)
        #expect(!policy.allowsCredits)
    }
}

/// Eigene Suite (ausgelagert aus `EnrichmentPolicyTests`, nur wegen `type_body_length`):
/// **Die Anreicherung kennt keine Schalter mehr** (B-796, Nutzerentscheid 2026-09-06).
///
/// Bis dahin konnten drei gespeicherte Werte („Artwork", „Infos & Bewertungen", „Besetzung &
/// Crew") Teile der Anreicherung abklemmen. Übrig bleibt die Zusage, die daraus folgt: **ein
/// gespeicherter Alt-Wert darf nichts mehr unterdrücken**. Das Aufräumen der Alt-Werte prüft
/// `LegacyTMDBKeychainTests`.
@Suite struct SubgroupHonoringTests {
    /// Frische Installation: alles an, Netzabrufe erlaubt.
    @Test func policyIsFullyEnabledOnAFreshInstall() {
        let policy = EnrichmentPolicy.standard

        #expect(policy.enrichmentEnabled)
        #expect(policy.allowsArtwork)
        #expect(policy.allowsInformation)
        #expect(policy.allowsCredits)
        #expect(policy.allowsNetworkRequests)
    }

    /// **Der wichtigste Test dieser Umstellung.** Wer eine Untergruppe früher abgeschaltet hatte,
    /// hat den Schalter heute nicht mehr, um sie zurückzuholen. Läse die Policy den alten Wert
    /// weiter, bliebe genau dieser Nutzer dauerhaft ohne Poster, Beschreibung oder Besetzung.
    @Test func storedLegacyValuesNoLongerSuppressAnything() throws {
        let suiteName = "EnrichmentPolicyTests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }
        defaults.set(false, forKey: "tmdbEnrichmentEnabled")
        defaults.set(false, forKey: "tmdbArtworkEnrichmentEnabled")
        defaults.set(false, forKey: "tmdbInformationEnrichmentEnabled")
        defaults.set(false, forKey: "tmdbCreditsEnrichmentEnabled")

        let policy = EnrichmentPolicy.standard

        #expect(policy.allowsArtwork)
        #expect(policy.allowsInformation)
        #expect(policy.allowsCredits)
        #expect(policy.allowsNetworkRequests)
    }
}

/// `EnrichmentPolicy.standard` bleibt „alles an" (seit B-902 PR 8 gibt es keinen Schalter mehr).
@Suite struct StandardEnrichmentPolicyTests {
    @Test func standardStaysFullyEnabled() {
        #expect(EnrichmentPolicy.standard.allowsNetworkRequests)
    }
}
