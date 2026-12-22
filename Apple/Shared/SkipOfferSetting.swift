import Foundation
import SwiftUI
import IPTVMetadata
import IPTVSync

/// Der Schalter „Überspringen-Knopf anzeigen“ (B-907 PR 5b) — gerätelokal, ab Werk **an**.
///
/// Schlüssel und Vorgabe stammen aus dem Paket (`SkipOfferPreference`), damit es kein zweites Literal gibt.
/// Der Schlüssel steht dort in `SourceScopedDefaultsReset.preservedKeys`: Wie `AutoplayNextEpisodeSetting.key`
/// ist der Schalter eine Geräte-Vorliebe, hängt nicht an der Quelle und überlebt den quellenbezogenen Reset.
/// Der vollständige App-Reset leert die Defaults und stellt damit die Werkseinstellung (an) wieder her.
///
/// **Aus heißt: kein Kontakt zu IntroDB und kein Knopf.** Gelesen wird er an zwei Stellen: beim Anhängen des
/// Zugangs an die Sitzung (`playerDependencies`) und im Wirkungsabschnitt des Dienstes (`isEnabled`, unter der
/// Fenstersperre). **Geschrieben wird er nur über `set`**: Der Schreiber nimmt dieselbe Sperre und wartet auf einen
/// laufenden Abschnitt, sonst bliebe für den Schalter dieselbe Lücke wie früher beim Netz.
enum SkipOfferSetting {
    static let key = SkipOfferPreference.key
    static let defaultValue = SkipOfferPreference.defaultValue

    /// Ein nie gesetzter Wert gilt als Werkseinstellung (an).
    static func isEnabled(_ defaults: UserDefaults = .standard) -> Bool {
        guard defaults.object(forKey: key) != nil else { return defaultValue }
        return defaults.bool(forKey: key)
    }

    /// Schreibt den Schalter unter der Sperre des Freigabefensters (nur dieser enge Weg nimmt
    /// sie für einen Schreiber). Ohne Fenster (Testmodus, Vorschau) schreibt es direkt. Beim Ausschalten widerruft
    /// er einen gebundenen Download-Vorab-Abruf sofort, damit auch eine noch offene Antwort nichts mehr speichert
    /// und eine wartende Staffelschleife geleert wird.
    static func set(
        _ isOn: Bool,
        defaults: UserDefaults = .standard,
        clearance: EpisodeSegmentClearance?,
        prefetch: EpisodeSegmentDownloadPrefetch? = nil
    ) {
        if let clearance {
            clearance.writeSwitch { defaults.set(isOn, forKey: key) }
        } else {
            defaults.set(isOn, forKey: key)
        }
        if !isOn { prefetch?.revokeAll() }
    }
}

/// Der freigegebene Fußtext unter dem Schalter (iPhone, iPad, Apple TV) — an einer Stelle, damit beide Flächen
/// denselben Wortlaut tragen. `@MainActor` wie `LegalNoticesText`: `LocalizedStringKey` ist nicht `Sendable`.
/// Der Schlüssel steht von Hand in `Localizable.xcstrings` (de und en), weil kein Werkzeug `LocalizedStringKey`-Werte
/// in Wertposition findet.
@MainActor
enum SkipOfferSettingText {
    static let footnote: LocalizedStringKey = """
        Zeigt bei Serienfolgen einen Knopf zum Überspringen von Intro, Rückblick und Abspann. \
        Die Zeitmarken kommen von IntroDB; dafür sendet die App die IMDb-Nummer der Serie sowie Staffel und Folge \
        an introdb.app. Aus: kein Kontakt zu IntroDB.
        """
}
