import Foundation
import Testing
import IPTVSync
@testable import IPTVMetadata
@testable import IPTVPlayer_iOS

/// B-907 PR 5b (Grenzliste Zeile 11): Der Schalter „Überspringen-Knopf anzeigen“ ist ab Werk an, gerätelokal, und
/// seine Beschriftung steht exakt in beiden Tabellen. Eigene Defaults je Test, nie `.standard`.
@Suite struct SkipOfferSettingHostedTests {
    private func freshDefaults() throws -> (UserDefaults, String) {
        let name = "SkipOfferSettingHostedTests.\(UUID().uuidString)"
        return (try #require(UserDefaults(suiteName: name)), name)
    }

    @Test func theDefaultIsOn() throws {
        let (defaults, name) = try freshDefaults()
        defer { defaults.removePersistentDomain(forName: name) }
        #expect(SkipOfferSetting.defaultValue)
        #expect(SkipOfferSetting.isEnabled(defaults), "ein nie gesetzter Wert gilt als an")
    }

    @Test func theKeyIsTheOneFromThePackage() {
        #expect(SkipOfferSetting.key == SkipOfferPreference.key)
        #expect(SkipOfferSetting.key == "skipOfferEnabled")
    }

    @Test func aStoredValueIsRead() throws {
        let (defaults, name) = try freshDefaults()
        defer { defaults.removePersistentDomain(forName: name) }
        defaults.set(false, forKey: SkipOfferSetting.key)
        #expect(!SkipOfferSetting.isEnabled(defaults))
        defaults.set(true, forKey: SkipOfferSetting.key)
        #expect(SkipOfferSetting.isEnabled(defaults))
    }

    @Test func settingWithoutAWindowWritesDirectly() throws {
        let (defaults, name) = try freshDefaults()
        defer { defaults.removePersistentDomain(forName: name) }
        SkipOfferSetting.set(false, defaults: defaults, clearance: nil)
        #expect(!SkipOfferSetting.isEnabled(defaults))
        SkipOfferSetting.set(true, defaults: defaults, clearance: nil)
        #expect(SkipOfferSetting.isEnabled(defaults))
    }

    /// E2: Das Umlegen des Schalters nimmt dieselbe Sperre wie ein Wirkungsabschnitt und wartet auf ihn.
    @Test func settingTheSwitchWritesUnderTheClearance() async throws {
        let (defaults, name) = try freshDefaults()
        defer { defaults.removePersistentDomain(forName: name) }
        nonisolated(unsafe) let shared = defaults
        let source = UUID()
        let clearance = EpisodeSegmentClearance()
        clearance.noteOnline(true)
        clearance.enterForeground(confirmedSources: [source])
        let held = WiringHeldSection()
        DispatchQueue.global().async {
            clearance.perform(.network, sourceID: source) { held.enter() }
        }
        #expect(await held.waitUntilArrived(), "ein Wirkungsabschnitt läuft und hält die Sperre")

        let wrote = WiringFlag(false)
        DispatchQueue.global().async {
            SkipOfferSetting.set(false, defaults: shared, clearance: clearance)
            wrote.value = true
        }
        for _ in 0..<50 where !wrote.value { try await Task.sleep(for: .milliseconds(2)) }
        #expect(!wrote.value, "das Schreiben wartet auf den laufenden Abschnitt")
        #expect(SkipOfferSetting.isEnabled(defaults), "der alte Wert gilt bis dahin")

        held.release()
        var rounds = 0
        while !wrote.value, rounds < 2_000 {
            try await Task.sleep(for: .milliseconds(5))
            rounds += 1
        }
        #expect(wrote.value)
        #expect(!SkipOfferSetting.isEnabled(defaults))
    }

    /// Die Beschriftung ist freigegeben (D3): deutsch „Überspringen-Knopf anzeigen“, englisch exakt „Show Skip Button“.
    @Test func theTitleIsVerbatimInBothLanguages() throws {
        #expect(try Self.localized("Überspringen-Knopf anzeigen", "de") == "Überspringen-Knopf anzeigen")
        #expect(try Self.localized("Überspringen-Knopf anzeigen", "en") == "Show Skip Button")
    }

    @Test(arguments: [
        "Aus bedeutet: kein Kontakt zu IntroDB.",
        """
        Zeigt bei Serienfolgen einen Knopf zum Überspringen von Intro, Rückblick und Abspann. \
        Die Zeitmarken kommen von IntroDB; dafür sendet die App die IMDb-Nummer der Serie sowie Staffel und Folge \
        an introdb.app. Aus: kein Kontakt zu IntroDB.
        """
    ])
    func everyNewKeyIsTranslated(key: String) throws {
        #expect(try Self.localized(key, "de") == key)
        let english = try Self.localized(key, "en")
        #expect(!english.isEmpty && english != key)
    }

    private static func localized(_ key: String, _ language: String) throws -> String {
        let path = try #require(Bundle.main.path(forResource: language, ofType: "lproj"))
        let bundle = try #require(Bundle(path: path))
        return bundle.localizedString(forKey: key, value: nil, table: nil)
    }
}
