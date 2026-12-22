import Foundation
import Testing
@testable import IPTVSync

/// Die quellenbezogenen Einstellungen — und nur die (B-743, Entscheid 4).
///
/// **Was diese Suite wirklich zeigt, nicht mehr:** Sie belegt, dass die Aufzählung die
/// bekannten quellenbezogenen Schlüssel trifft und keinen der ausdrücklich erhaltenen. Sie kann
/// **nicht** belegen, dass die Aufzählung vollständig ist — `UserDefaults` kennt keine Typen, an
/// denen sich „quellenbezogen" ablesen ließe. Wer einen neuen solchen Schlüssel einführt, muss
/// ihn eintragen; das ist ein Wartungspunkt, kein lösbares Problem.
@Suite struct SourceScopedDefaultsResetTests {
    @Test func fixedKeysMatch() {
        #expect(SourceScopedDefaultsReset.matches("activeSourceID"))
        #expect(SourceScopedDefaultsReset.matches("catalogLanguageFilter"))
        #expect(SourceScopedDefaultsReset.matches("recentSearchQueries"))
        #expect(SourceScopedDefaultsReset.matches("hasCompletedOnboarding"))
    }

    /// Die Sortierung wird je Katalogart gebildet (`"sortOrder.\(kindRaw)"`). Alle drei Arten
    /// müssen fallen — eine übersehene ließe die Sortierung einer Quelle zurück, die es nicht
    /// mehr gibt.
    @Test func everyCatalogKindSortOrderIsCovered() {
        for art in ["live", "vod", "series"] {
            #expect(SourceScopedDefaultsReset.matches("sortOrder.\(art)"))
        }
    }

    /// **Die Abweichung vom Plan, belegt:** Auswahl-Schlüssel tragen die Quellenkennung im
    /// Namen. Eine reine Liste könnte sie nicht treffen; deshalb gibt es Präfixe.
    @Test func perSourceSelectionKeysAreCoveredByPrefix() {
        let quelle = UUID().uuidString.lowercased()
        #expect(SourceScopedDefaultsReset.matches("discoverGroupSelection.\(quelle).vod"))
        #expect(SourceScopedDefaultsReset.matches("heroGroupSelection.\(quelle).vod"))
    }

    /// Die allgemeinen Einstellungen bleiben — das ist der ganze Unterschied zwischen der
    /// Aufräum- und der Voll-Variante.
    @Test func preservedKeysAreNeverMatched() {
        for schluessel in SourceScopedDefaultsReset.preservedKeys {
            #expect(
                !SourceScopedDefaultsReset.matches(schluessel),
                "\(schluessel) sollte erhalten bleiben, wird aber gelöscht."
            )
        }
    }

    /// B-902: Die Zähler des TMDB-Schlüssels und seines Haltegrunds gehören zum gerätelokalen Schlüssel und
    /// überleben den quellenbezogenen Reset. Die Schlüssel stehen in `IPTVMetadata`
    /// (`TMDBKeyConfiguration`); diese Zeichenketten sind die Gegenseite, und `KeyVendingDefaultsNamesTests`
    /// nagelt die Werte dort fest.
    @Test func theTMDBKeyCountersArePreservedAndNeverMatched() {
        for name in ["tmdbKeyGeneration", "tmdbKeyNoticeGeneration"] {
            #expect(SourceScopedDefaultsReset.preservedKeys.contains(name))
            #expect(!SourceScopedDefaultsReset.keys.contains(name))
            #expect(!SourceScopedDefaultsReset.matches(name))
        }
    }

    /// B-909: Der Zähler des MDBList-Schlüssels gehört zum Schlüsselbund-Platz und überlebt den
    /// quellenbezogenen Reset. Der Schlüssel steht in `IPTVMetadata` (`MDBListKeyConfiguration`);
    /// `MDBListKeyConfigurationTests` nagelt den Wert dort fest.
    @Test func theMDBListKeyCounterIsPreservedAndNeverMatched() {
        let name = "mdblistKeyGeneration"
        #expect(SourceScopedDefaultsReset.preservedKeys.contains(name))
        #expect(!SourceScopedDefaultsReset.keys.contains(name))
        #expect(!SourceScopedDefaultsReset.matches(name))
    }

    /// B-909: Tageszähler, Kontozustand und zuletzt gesehener Abdruck des MDBList-Zugangs überleben den
    /// quellenbezogenen Reset (die Schlüsselnamen nageln `MDBListGateTests` in `IPTVMetadata` fest).
    @Test(arguments: ["mdblistDayCounter", "mdblistAccountState", "mdblistLastSeenFingerprint"])
    func theMDBListAccessKeysArePreservedAndNeverMatched(name: String) {
        #expect(SourceScopedDefaultsReset.preservedKeys.contains(name))
        #expect(!SourceScopedDefaultsReset.keys.contains(name))
        #expect(!SourceScopedDefaultsReset.matches(name))
    }

    /// B-907: Tageszähler und Server-Pause des Abschnittsdienstes überleben den quellenbezogenen Reset (die
    /// Schlüsselnamen nageln `IntroDBGateDecisionTests` in `IPTVMetadata` fest) — sonst begänne der
    /// Tagesdeckel nach jedem Quellenwechsel neu.
    @Test(arguments: ["introdbDayCounter", "introdbServerPause"])
    func theIntroDBAccessKeysArePreservedAndNeverMatched(name: String) {
        #expect(SourceScopedDefaultsReset.preservedKeys.contains(name))
        #expect(!SourceScopedDefaultsReset.keys.contains(name))
        #expect(!SourceScopedDefaultsReset.matches(name))
    }

    /// B-907 (PR 5a): Der Schalter „Überspringen-Knopf anzeigen“ ist eine Geräte-Vorliebe, ab Werk an, und überlebt
    /// den quellenbezogenen Reset.
    @Test func theSkipOfferSwitchKeyIsPreservedAndTheDefaultIsOn() {
        #expect(SkipOfferPreference.key == "skipOfferEnabled")
        #expect(SkipOfferPreference.defaultValue)
        #expect(SourceScopedDefaultsReset.preservedKeys.contains(SkipOfferPreference.key))
        #expect(!SourceScopedDefaultsReset.keys.contains(SkipOfferPreference.key))
        #expect(!SourceScopedDefaultsReset.matches(SkipOfferPreference.key))
    }

    /// B-882: Die Darstellung „Plakat"/„Szenenbild" ist eine Geräte-Vorliebe und überlebt den
    /// quellenbezogenen Reset. Der Schlüssel steht in `IPTVDesignSystem` (`ArtworkPresentation.key`);
    /// `ArtworkPresentationTests` nagelt den Wert dort fest.
    @Test func artworkPresentationIsPreservedAndNeverMatched() {
        #expect(SourceScopedDefaultsReset.preservedKeys.contains("artworkPresentationStyle"))
        #expect(!SourceScopedDefaultsReset.matches("artworkPresentationStyle"))
        #expect(SourceScopedDefaultsReset.preservedKeys.contains("artworkPresentationDetailStyle"))
        #expect(!SourceScopedDefaultsReset.matches("artworkPresentationDetailStyle"))
    }

    /// B-878: Die Ansicht der Live-Kategorien („Liste"/„EPG aus") ist eine Geräte-Vorliebe und überlebt
    /// den quellenbezogenen Reset. Der Schlüssel steht in `IPTVDesignSystem`
    /// (`LiveCategoryLayout.storageKey`); `LiveCategoryLayoutTests` nagelt den Wert dort fest.
    @Test func liveCategoryLayoutIsPreservedAndNeverMatched() {
        #expect(SourceScopedDefaultsReset.preservedKeys.contains("liveCategoryLayout"))
        #expect(!SourceScopedDefaultsReset.matches("liveCategoryLayout"))
    }

    /// B-898 R8b-2 (N5 = a): der zweite Schlüssel „Programm anzeigen“ steht in derselben Liste. Der Wert steht in
    /// `IPTVDesignSystem` (`LiveCategoryChoice.programmeStorageKey`); `LiveCategoryLayoutTests` nagelt ihn dort fest.
    @Test func liveCategoryProgrammeSwitchIsPreservedAndNeverMatched() {
        #expect(SourceScopedDefaultsReset.preservedKeys.contains("liveCategoryShowsProgramme"))
        #expect(!SourceScopedDefaultsReset.matches("liveCategoryShowsProgramme"))
    }

    /// Die beiden Listen dürfen sich nicht überschneiden — ein Schlüssel, der in beiden steht,
    /// wäre ein Widerspruch, den nur dieser Test findet.
    @Test func theTwoListsAreDisjoint() {
        let zuLoeschen = Set(SourceScopedDefaultsReset.keys)
        let zuErhalten = Set(SourceScopedDefaultsReset.preservedKeys)
        #expect(zuLoeschen.isDisjoint(with: zuErhalten))
    }

    /// Über einer echten Domain: Genau die quellenbezogenen Schlüssel werden benannt.
    @Test func keysToRemovePicksOnlyTheSourceScopedOnes() {
        let quelle = UUID().uuidString.lowercased()
        let domain: [String: Any] = [
            "activeSourceID": "irgendwas",
            "sortOrder.vod": "nameAsc",
            "discoverGroupSelection.\(quelle).vod": Data(),
            "heroGroupSelection.\(quelle).vod": Data(),
            "appearanceMode": "dark",
            "playbackPrefersNativePlayer": true,
            "icloud.syncDisabled": false
        ]

        let entfernt = Set(SourceScopedDefaultsReset.keysToRemove(in: domain))

        #expect(entfernt == [
            "activeSourceID",
            "sortOrder.vod",
            "discoverGroupSelection.\(quelle).vod",
            "heroGroupSelection.\(quelle).vod"
        ])
    }

    /// Ein unbekannter Schlüssel wird nicht angefasst. Die Vorgabe ist „erhalten", nicht
    /// „löschen" — bei einer Aufräum-Variante ist das die sichere Richtung.
    @Test func unknownKeysAreLeftAlone() {
        #expect(!SourceScopedDefaultsReset.matches("irgendwasNeues"))
        #expect(!SourceScopedDefaultsReset.matches("sortOrder"))
    }

    /// Der scharfe Rand der Präfixe: „heroGroupSelectionRevision" ist ein **fester** Schlüssel
    /// und darf nicht versehentlich über das Präfix „heroGroupSelection." mitlaufen — er tut es
    /// nicht, weil der Punkt fehlt. Der Test hält diese Feinheit fest, statt sie zu behaupten.
    @Test func revisionKeysMatchAsFixedKeysNotByPrefix() {
        #expect(SourceScopedDefaultsReset.keys.contains("heroGroupSelectionRevision"))
        #expect(
            !SourceScopedDefaultsReset.keyPrefixes.contains {
                "heroGroupSelectionRevision".hasPrefix($0)
            }
        )
    }
}
