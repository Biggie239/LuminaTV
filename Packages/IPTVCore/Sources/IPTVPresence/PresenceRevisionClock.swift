import Foundation

/// Vergabe der Revisionsnummern einer Präsenzmeldung (siehe `PresencePayload.revision`).
///
/// Regel: `max((last ?? 0) + 1, Millisekunden seit 1970 von now)`. Dadurch gilt:
/// - **streng wachsend**, solange der zuletzt vergebene Wert bekannt ist, auch wenn die Uhr
///   zurückgestellt wird (Zeitkorrektur, Zeitzonen- oder Netzzeit-Sprung) und auch über einen Neustart;
/// - **springt mit der Uhr nach vorn**, wenn diese weiter ist, sinkt aber nie.
///
/// Der Absender muss die zuletzt vergebene Revision speichern (gerätelokal in der Keychain neben der
/// Gerätekennung; die Ablage verdrahtet PR 2) und beim nächsten Aufruf als `last` übergeben.
///
/// **Akzeptierte Restgrenze:** Gehen der gespeicherte Wert (Neuinstallation) **und** gleichzeitig
/// die Uhrgenauigkeit verloren (Uhr zurückgestellt), kann die neue Revision unter der zuletzt
/// bekannten der alten Installation liegen. Empfänger verwerfen die neuen Meldungen dann, bis die
/// alte Meldung nach höchstens 5 Minuten (`PresenceProtocol.validity`) verfällt; danach gilt die
/// neue wieder. Der Fehler heilt sich also selbst und ist durch den Verfall begrenzt.
public enum PresenceRevisionClock {
    public static func next(after last: UInt64?, now: Date) -> UInt64 {
        let millis = now.timeIntervalSince1970 * 1000
        let fromClock: UInt64 = millis.isFinite && millis > 0 && millis < 1e19 ? UInt64(millis) : 0
        let successor = (last ?? 0) &+ 1
        // Überlauf (praktisch unerreichbar) darf die Nummer nicht auf 0 zurückfallen lassen.
        return successor == 0 ? UInt64.max : max(successor, fromClock)
    }
}
