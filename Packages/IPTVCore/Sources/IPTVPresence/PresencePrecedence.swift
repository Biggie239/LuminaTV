import Foundation

/// Vorfahrt bei zwei Wiedergaben auf demselben Konto: **Wer später startet, gewinnt; einer älteren
/// Wiedergabe weicht man nie.** Damit läuft bei einem Doppelstart binnen Sekunden der später
/// gestartete Film weiter und der frühere endet mit Meldung. Beide Seiten rechnen mit denselben Werten und kommen
/// zum selben Ergebnis, weil bei gleicher Startzeit die Gerätekennung entscheidet.
public enum PresencePrecedence {
    /// Gilt `true`, wenn *wir* unsere Wiedergabe beenden sollen, weil die fremde Wiedergabe Vorfahrt hat.
    public static func shouldYield(
        ownStart: Date,
        ownID: PresenceDeviceID,
        foreignStart: Date,
        foreignID: PresenceDeviceID
    ) -> Bool {
        if foreignStart != ownStart { return foreignStart > ownStart }
        // Gleichstand: Die größere Kennung gewinnt. Bei identischer Kennung (darf nicht vorkommen) weicht niemand.
        return foreignID > ownID
    }
}
