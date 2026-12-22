import Foundation
import Observation
import IPTVSync

// B-908 (Nutzerentscheid 2026-12-12): Der **Reparaturstand der Titelkennungen** je Quelle. Er ist eine zusätzliche Größe
// im Auslöser, in der Erfassung und im Schlüssel der vorbereiteten Zahl **der Favoriten-Flächen** (Zahl, Tab, Sterne, Kartenmenü, Startseite) —
// und nirgends sonst. Insbesondere hebt er weder die Katalog-Generation noch den Katalogzähler: Wiedergabe-Freigabe, Fortsetzen-Angebote,
// Download-Vorababrufe, Hero- und Detail-Caches bleiben vom Abschluss der Reparatur unberührt.
//
// Gerätelokal und nur im Speicher (kein Schema, keine Synchronisierung): Nach einem Neustart ist der Stempel selbst die Wahrheit; der
// Stand ist nur der Wecker für Flächen, die **vor** dem Abschluss ungebündelt lasen.

/// Zählt je Quelle, wie oft die Titelkennungs-Reparatur seit dem Start einen gültigen Abschluss gemeldet hat.
@MainActor
@Observable
final class TitleKeyRehealStand {
    static let shared = TitleKeyRehealStand()

    private var counts: [UUID: Int] = [:]

    /// Der Stand der Quelle (beobachtbar). Ohne Quelle und ohne Abschluss 0.
    func stand(for sourceID: UUID?) -> Int {
        sourceID.flatMap { counts[$0] } ?? 0
    }

    /// Die **Schreibstelle:** Ein Signal wirkt nur, wenn es hier noch gültig ist (kein Reset, kein Import seit seiner Entstehung).
    /// Ein ungültiges ändert nichts.
    @discardableResult
    func note(_ signal: TitleKeyStampSignal) -> Bool {
        guard signal.isCurrent else { return false }
        counts[signal.sourceID, default: 0] += 1
        return true
    }
}
