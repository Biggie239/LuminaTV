import Foundation
import Synchronization

/// **Ausfall-Zähler des Abspiel-Stempels** (B-908, Nutzerentscheid zur Sperrkette): Wie oft ein Stempel an einem
/// **vorübergehenden** Grund scheiterte, je Quelle, nur im Speicher. Er steigt, wenn die Katalogklammer besetzt war, ein
/// aktueller Stempel oder ein gültiges vorgelesenes Verzeichnis fehlte oder der Nachweis warf. Er steigt **nicht** bei einem dauerhaft
/// unbelegbaren Fall (Verzeichnis widerspricht, Behauptung passt nicht, Tor geschlossen).
///
/// Wofür: Das spätere Nachholen (#976) nimmt den Zähler in den Schlüssel der Fortschrittsklassen, damit ein Ausfall im selben
/// Schlüsselstand einen neuen Lauf auslöst. Hier wird er nur geführt; gelesen wird er erst dort.
final class StampOutageCounter: Sendable {
    static let shared = StampOutageCounter()

    private let counts = Mutex<[UUID: Int]>([:])

    func value(sourceID: UUID) -> Int { counts.withLock { $0[sourceID] ?? 0 } }

    func note(sourceID: UUID) { counts.withLock { $0[sourceID, default: 0] += 1 } }
}
