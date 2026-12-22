import Foundation

/// Schlüssel und Werkseinstellung des Schalters „Überspringen-Knopf anzeigen“ (B-907). **Gerätelokal**
/// (`@AppStorage` / UserDefaults), kein CloudKit, kein SwiftData-Feld. **Ab Werk AN.** Aus heißt: kein Kontakt zu
/// IntroDB und kein Knopf.
///
/// Bewusst nur Schlüssel und Vorgabe — Muster `AdultSearchFilterSetting`. Der Schlüssel steht in
/// `SourceScopedDefaultsReset.preservedKeys`: Der Schalter ist eine Geräte-Vorliebe und überlebt den
/// quellenbezogenen Reset. Liegt im Paket, damit Schlüssel und Vorgabe getestet sind und die App sie nutzt.
public enum SkipOfferPreference {
    public static let key = "skipOfferEnabled"
    public static let defaultValue = true
}
