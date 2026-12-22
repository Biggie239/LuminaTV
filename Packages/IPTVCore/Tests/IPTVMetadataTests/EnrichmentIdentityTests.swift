import Foundation
import Testing
@testable import IPTVMetadata

/// Die eine Identität einer Katalogzeile: Aus ihr werden Platten-Schlüssel und Anzeige-Schlüssel
/// abgeleitet, damit die beiden nicht mehr unabhängig voneinander entstehen.
@Suite struct EnrichmentIdentityTests {

    /// `0` und negative Werte sind Panel-Platzhalter und gelten als „keine Kennung".
    @Test func placeholderIDsAreNormalizedAway() throws {
        for placeholder in [0, -1, -4] {
            let identity = try #require(
                EnrichmentIdentity(title: "Der Zwilling", mediaType: .movie, providerTMDBID: placeholder)
            )
            #expect(identity.providerTMDBID == nil)
            #expect(identity.providerKey == nil)
        }
        let valid = try #require(EnrichmentIdentity(title: "Der Zwilling", mediaType: .movie, providerTMDBID: 7))
        #expect(valid.providerTMDBID == 7)
        #expect(valid.providerKey == EnrichmentIdentity.ProviderKey(mediaType: .movie, id: 7))
    }

    /// Zwei gleichnamige Titel mit verschiedenen Kennungen teilen sich keinen Anzeige-Eintrag.
    @Test func namesakesWithDifferentIDsHaveDifferentDisplayKeys() throws {
        let first = try #require(EnrichmentIdentity(title: "Der Zwilling", mediaType: .movie, providerTMDBID: 1))
        let second = try #require(EnrichmentIdentity(title: "Der Zwilling", mediaType: .movie, providerTMDBID: 2))
        #expect(first.displayKey != second.displayKey)
        #expect(first.searchKey == second.searchKey, "Auf der Platte teilen sie sich den Namen.")
    }

    /// Ohne Kennung (und bei den Platzhaltern) ist der Anzeige-Schlüssel der der Namensidentität —
    /// M3U-Titel und alle titelbasierten Leser finden ihre Einträge unverändert.
    @Test func withoutAnIDDisplayKeyEqualsTheSearchKeyIdentity() throws {
        let plain = try #require(EnrichmentIdentity(title: "Der Zwilling", mediaType: .movie))
        let nilID = try #require(EnrichmentIdentity(title: "Der Zwilling", mediaType: .movie, providerTMDBID: nil))
        let zero = try #require(EnrichmentIdentity(title: "Der Zwilling", mediaType: .movie, providerTMDBID: 0))
        let withID = try #require(EnrichmentIdentity(title: "Der Zwilling", mediaType: .movie, providerTMDBID: 7))

        #expect(plain.displayKey == nilID.displayKey)
        #expect(plain.displayKey == zero.displayKey)
        #expect(plain.displayKey != withID.displayKey)
        #expect(withID.droppingProviderID.displayKey == plain.displayKey)
    }

    @Test func droppingTheProviderIDKeepsTitleAndSearchKey() throws {
        let withID = try #require(EnrichmentIdentity(title: "DE - Matrix 4K", mediaType: .movie, providerTMDBID: 603))
        let dropped = withID.droppingProviderID

        #expect(dropped.providerTMDBID == nil)
        #expect(dropped.title == withID.title)
        #expect(dropped.mediaType == withID.mediaType)
        #expect(dropped.searchKey == withID.searchKey)
        #expect(dropped.droppingProviderID == dropped)
    }

    /// Der Platten-Schlüssel ist exakt der, den `TMDBLookup` beim Schreiben bildet.
    @Test func searchKeyMatchesTitleSearchKeyMake() throws {
        for title in ["The Matrix", "DE - Matrix 4K Remux (1999)", "Der Zwilling"] {
            for mediaType in TitleMediaType.allCases {
                let identity = try #require(EnrichmentIdentity(title: title, mediaType: mediaType))
                #expect(identity.searchKey == TitleSearchKey.make(title: title, mediaType: mediaType, year: nil))
            }
        }
    }

    @Test func aTitleWithoutAUsableNameHasNoIdentity() {
        #expect(EnrichmentIdentity(title: "", mediaType: .movie) == nil)
        #expect(EnrichmentIdentity(title: "   ", mediaType: .tv, providerTMDBID: 5) == nil)
    }
}
