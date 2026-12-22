import Foundation
import Testing
@testable import IPTVSync

struct EPGOriginStatusTests {
    private let credentialURL = "https://user:secret@provider.example/xmltv.php?username=demo&password=pass123"

    @Test func localOverrideWinsOverHeaderAndMarker() {
        let status = EPGOriginStatus.resolve(
            hasLocalOverride: true, overrideExpected: true, originRaw: "header"
        )
        #expect(status == .customAddress)
        #expect(status.statusWord == "Eigene Adresse")
    }

    @Test func markerWithoutLocalOverrideIsMissingOnDevice() {
        let status = EPGOriginStatus.resolve(
            hasLocalOverride: false, overrideExpected: true, originRaw: "derived"
        )
        #expect(status == .customAddressMissingOnDevice)
    }

    @Test func derivedOriginIsAutomaticallyConfigured() {
        let status = EPGOriginStatus.resolve(
            hasLocalOverride: false, overrideExpected: false, originRaw: "derived"
        )
        #expect(status == .automaticallyConfigured)
        #expect(status.statusWord == "Automatisch eingerichtet")
    }

    @Test func headerOriginIsFromPlaylist() {
        let status = EPGOriginStatus.resolve(
            hasLocalOverride: false, overrideExpected: false, originRaw: "header"
        )
        #expect(status == .fromPlaylist)
        #expect(status.statusWord == "Aus der Playlist")
    }

    @Test func missingOriginIsUnavailable() {
        let status = EPGOriginStatus.resolve(
            hasLocalOverride: false, overrideExpected: false, originRaw: nil
        )
        #expect(status == .unavailable)
        #expect(status.statusWord == "Kein Programm verfügbar")
    }

    /// T4 (B-733 PR 5, Punkt 2): Der gespeicherte Verlaufswert `"custom"` darf NICHT als aktueller
    /// Zustand gelesen werden, sobald weder eine lokale Übersteuerung noch ein Marker vorliegen —
    /// genau der Fall, wenn der Nutzer eine zuvor erfolgreiche eigene Adresse löscht und danach
    /// „Später" statt Aktualisieren wählt. `originRaw` bleibt dabei auf dem alten Erfolgswert
    /// stehen (PR 3, VERLAUF-Entscheidung), darf die Anzeige aber nicht mehr als „Eigene Adresse"
    /// zeigen.
    @Test func staleCustomOriginWithoutAnyOverrideIsNotCustomAddress() {
        let status = EPGOriginStatus.resolve(
            hasLocalOverride: false, overrideExpected: false, originRaw: "custom"
        )
        #expect(status != .customAddress)
        #expect(status == .unavailable)
    }

    /// T3 (B-733 PR 5, Punkt 3): läuft über ALLE Fälle (`CaseIterable`), nicht über eine von Hand
    /// gepflegte Liste — sonst hat der Test dieselbe Schwäche wie der aus Punkt 4. Ergänzt beide
    /// `EPGMissingOnDeviceHint`-Sätze, weil sie denselben blinden Fleck teilen (dynamischer
    /// Lokalisierungsschlüssel über `String.LocalizationValue`, den `extractLocStrings` nicht sieht).
    @Test func everyStatusWordAndHintExistsInBothLocalizationTables() {
        let root = localizableStringsRoot()
        let deTable = loadKeys(root.appendingPathComponent("Apple/Shared/Localizable.xcstrings"), language: "de")
        let enTable = loadKeys(root.appendingPathComponent("Apple/Shared/Localizable.xcstrings"), language: "en")

        var keys = EPGOriginStatus.allCases.map(\.statusWord)
        keys.append(EPGMissingOnDeviceHint.tvOS)
        keys.append(EPGMissingOnDeviceHint.iOS)

        for key in keys {
            #expect(deTable.contains(key), "Fehlt im Catalog (de): \(key)")
            #expect(enTable.contains(key), "Fehlt im Catalog (en): \(key)")
        }
    }

    /// Punkt 4 (B-733 PR 5): Der Vorgänger-Test verglich feste Zeichenketten gegen eine Konstante
    /// aus derselben Datei — er konnte nicht fehlschlagen. Diese Fassung schickt eine ECHTE,
    /// credential-behaftete Zeichenkette durch `resolve(...)` selbst (nicht nur durch `statusWord`
    /// isoliert) und prüft, dass sie nirgends im Ergebnis auftaucht — genau der Weg, über den eine
    /// Adresse tatsächlich hereinkäme, würde `resolve` sie je durchreichen.
    @Test func resolveNeverEchoesAForeignOriginValueIntoTheDisplayedWord() {
        let status = EPGOriginStatus.resolve(
            hasLocalOverride: false, overrideExpected: false, originRaw: credentialURL
        )
        #expect(status == .unavailable)
        #expect(status.statusWord.contains(credentialURL) == false)
    }

    @Test func statusWordsNeverContainAddressOrCredentials() {
        for status in EPGOriginStatus.allCases {
            #expect(status.statusWord.contains(credentialURL) == false)
            #expect(status.statusWord.contains("password") == false)
            #expect(status.statusWord.contains("provider.example") == false)
            #expect(status.statusWord.contains("http") == false)
        }
    }

    // MARK: - Hilfsfunktionen (Lokalisierungstabellen laden)

    private func localizableStringsRoot() -> URL {
        // `#filePath` liegt unter `Packages/IPTVCore/Tests/IPTVSyncTests/<Datei>.swift` — fünf
        // Ebenen hoch (Dateiname + vier Verzeichnisse) zum Repo-Root, von dem aus
        // `Apple/Shared/…` erreichbar ist.
        var url = URL(fileURLWithPath: #filePath)
        for _ in 0..<5 { url.deleteLastPathComponent() }
        return url
    }

    /// Liest eine Sprache aus dem String Catalog.
    private func loadTable(_ url: URL, language: String) -> [String: String] {
        guard let data = try? Data(contentsOf: url),
              let catalog = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let strings = catalog["strings"] as? [String: [String: Any]] else {
            Issue.record("Konnte den String Catalog nicht lesen: \(url.path)")
            return [:]
        }
        return strings.compactMapValues { entry in
            let localizations = entry["localizations"] as? [String: [String: [String: String]]]
            return localizations?[language]?["stringUnit"]?["value"]
        }
    }

    private func loadKeys(_ url: URL, language: String) -> Set<String> {
        Set(loadTable(url, language: language).keys)
    }
}
