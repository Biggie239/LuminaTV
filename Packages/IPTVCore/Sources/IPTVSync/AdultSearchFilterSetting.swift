import Foundation

/// Schlüssel und Werkseinstellung des Suchfilters „Erwachseneninhalte in der Suche ausblenden"
/// (B-838). **Gerätelokal** (`@AppStorage` / UserDefaults), kein CloudKit, kein SwiftData-Feld —
/// dieselbe Linie wie alle übrigen Verhaltensschalter. **Ab Werk AN:** Wer nichts einstellt, bekommt
/// keine Erwachsenen-Treffer in der Suche.
///
/// Bewusst nur Schlüssel und Vorgabe: Alle Leser (Suche, Einstellungen auf iPhone/iPad und Apple TV,
/// Rail-Chip) lesen über `@AppStorage(key)` mit `defaultValue`, damit ein unbelegter Schlüssel überall
/// dasselbe heißt. Eine zweite Lesefunktion würde daneben nur eine zweite Wahrheit erzeugen.
/// Liegt im Paket, damit der Schlüssel (er steht auf den Geräten) und die Vorgabe getestet sind.
public enum AdultSearchFilterSetting {
    public static let key = "searchExcludesAdultContent"
    public static let defaultValue = true
}
