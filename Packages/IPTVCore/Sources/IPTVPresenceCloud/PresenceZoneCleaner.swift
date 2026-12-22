import Foundation
import IPTVSync

/// Der Reset-Schritt `.deletePresenceZone` (B-860, ADR 0008 Punkt 5): löscht die Zone `Presence`
/// samt Schlüssel und allen Präsenzen.
///
/// - **Fehlende Zone ist Erfolg:** Der Schritt ist idempotent und übersteht eine Wiederaufnahme
///   (auch den Fall, dass ein anderes Gerät die Zone schon gelöscht hat).
/// - **Jeder andere Fehler wird geworfen** — fail-closed: Die Fehlerkarte bietet Erneut versuchen und
///   Aufgeben; ein stilles Überspringen ließe Schlüssel und Präsenzen in iCloud stehen.
/// - **Prüft die Reset-Sperre bewusst nicht:** Der Schritt läuft *unter* der gehaltenen Sperre; sie
///   gilt den Schreibern der App, nicht dem Reset selbst. Dass der Präsenzdienst währenddessen nichts
///   schreibt, sichert dessen `cancelInFlightWork()` (Reset-Teilnehmer) plus die Sperre an jeder
///   seiner Mutationen.
public struct PresenceZoneCleaner: AppResetPresenceZoneCleaning {
    private let client: any PresenceZoneClient

    public init(client: any PresenceZoneClient) {
        self.client = client
    }

    public func deletePresenceZone() async throws {
        do {
            try await client.deleteZone()
        } catch PresenceCloudError.zoneNotFound {
            return
        }
    }
}
