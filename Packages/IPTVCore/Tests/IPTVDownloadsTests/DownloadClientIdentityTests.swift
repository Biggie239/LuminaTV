import Foundation
import Testing
import IPTVModels
@testable import IPTVSync
@testable import IPTVDownloads

/// Die Client-Kennung der Download-Sitzungen (B-654).
///
/// Der Adapter selbst ist nicht testbar — das App-Target hat kein Test-Target. Prüfbar ist genau
/// das, was er setzt, und die eine Eigenschaft, an der der Fehler hing: Die Kennung darf unter
/// keiner Eingabe leer werden.
@Suite struct DownloadClientIdentityTests {

    @Test func theIdentityNamesTheAppAndItsVersion() {
        #expect(DownloadClientIdentity.userAgent(name: "LuminaTV", version: "1.0") == "LuminaTV/1.0")
    }

    /// **Der eigentliche Fehlerfall.** Ein Anbieter weist eine leere Kennung genauso ab wie eine
    /// fehlende; eine aus leeren Bundle-Angaben gebaute Kennung hätte den Fehler nur verschoben.
    @Test func anUnusablePartNeverProducesAnEmptyIdentity() {
        let unusable = ["", "   ", "\n", "///", "   /  "]
        for name in unusable {
            for version in unusable {
                let agent = DownloadClientIdentity.userAgent(name: name, version: version)
                #expect(agent == "LuminaTV/1.0")
            }
        }
    }

    /// Fällt nur ein Teil aus, bleibt der andere erhalten — der Rückgriff gilt je Bestandteil.
    @Test func aUsablePartSurvivesAnUnusableOne() {
        #expect(DownloadClientIdentity.userAgent(name: "", version: "2.7") == "LuminaTV/2.7")
        #expect(DownloadClientIdentity.userAgent(name: "Testbau", version: "") == "Testbau/1.0")
    }

    /// Trennzeichen dürfen nicht **innerhalb** eines Bestandteils stehen, sonst bedeutet die
    /// Kennung formal etwas anderes, als sie soll.
    @Test func separatorsInsideAPartAreRemoved() {
        #expect(DownloadClientIdentity.userAgent(name: "Lumina TV", version: "1.0") == "LuminaTV/1.0")
        #expect(DownloadClientIdentity.userAgent(name: "a/b", version: "1.0") == "ab/1.0")
        #expect(
            DownloadClientIdentity.userAgent(name: "LuminaTV", version: "1.0 (42)") == "LuminaTV/1.042"
        )
    }

    /// Punkt, Bindestrich und Unterstrich sind gültige Bestandteile einer Version und bleiben.
    @Test func versionPunctuationIsKept() {
        #expect(
            DownloadClientIdentity.userAgent(name: "LuminaTV", version: "1.2.3-beta_4")
                == "LuminaTV/1.2.3-beta_4"
        )
    }

    @Test func theHeadersCarryExactlyTheIdentity() {
        let headers = DownloadClientIdentity.headers(name: "LuminaTV", version: "1.0")
        #expect(headers == ["User-Agent": "LuminaTV/1.0"])
    }
}
