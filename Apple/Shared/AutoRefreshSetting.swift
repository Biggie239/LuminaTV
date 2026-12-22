import Foundation
import IPTVModels

/// Die gewählte Schwelle für die automatische Aktualisierung der aktiven Quelle (B-773/B-774).
///
/// **Gerätelokal, bewusst nicht über iCloud** — dieselbe Linie wie alle bestehenden
/// Verhaltensschalter (`PlaybackBufferSetting`, `LiveZapSetting`): Es gibt kein
/// `NSUbiquitousKeyValueStore` und kein synchronisiertes Einstellungsmodell in diesem Projekt,
/// und der geprüfte Zeitstempel selbst bleibt ohnehin je Gerät unterschiedlich (Plan §2(e)).
///
/// **Eigene Datei statt Anbau an `AppPlaybackEngineFactory`**: Die dortigen Schalter sind
/// ausschließlich Wiedergabe-Einstellungen; diese hier steuert, OB überhaupt automatisch
/// importiert wird — ein eigenes Thema. Neue Dateien im App-Target verlangen ohnehin einen
/// XcodeGen-Lauf, unabhängig davon, ob dieser Schalter dort mitwohnt oder nicht.
enum AutoRefreshSetting {
    static let key = "sourceAutoRefreshThreshold"

    /// Ein unbelegter oder unbekannter Schlüssel fällt auf die Werkseinstellung `off` zurück
    /// (Entscheidung k) — deckt den Erststart genauso ab wie einen Wert, den eine ältere Fassung
    /// geschrieben hat.
    static var threshold: AutoRefreshThreshold {
        UserDefaults.standard.string(forKey: key)
            .flatMap(AutoRefreshThreshold.init(rawValue:)) ?? .default
    }
}
