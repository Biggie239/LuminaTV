import Foundation

/// Ergebnis der Fehlversuchs-Prüfung.
public enum PINAttemptDecision: Sendable, Equatable {
    case allowed
    /// Verbleibende Wartezeit in Sekunden (> 0).
    case wait(TimeInterval)
    /// Der gespeicherte Startpunkt ist unbrauchbar (Uhr zurückgestellt oder Zeitpunkt fehlt).
    /// Der Aufrufer **speichert `lastFailure = from`** und lässt `duration` Sekunden warten.
    /// Ab dem nächsten Aufruf mit dem gespeicherten Startpunkt läuft die Wartezeit normal ab —
    /// weder ein sofortiger Versuch noch ein endlos neu startendes Warten.
    case restartWait(from: Date, duration: TimeInterval)
}

/// Reine Entscheidung, ob ein PIN-Versuch jetzt erlaubt ist (B-876). Zähler und Zeitpunkt
/// liegen im Schlüsselbund; diese Funktion kennt weder Speicher noch Uhr.
///
/// **Staffel:** Die ersten fünf Fehlversuche sind frei. Nach dem 5. Fehlversuch gilt 60 s
/// Wartezeit, nach dem 6. 300 s, nach dem 7. 900 s, ab dem 8. 3 600 s (Deckel).
///
/// **Uhr zurückgestellt oder Zeitpunkt fehlt:** Die Wartezeit beginnt von vorn, und zwar mit einem
/// neuen Startpunkt (`restartWait`), den der Aufrufer speichert. Ein Zurückdrehen verkürzt sie
/// nie. Das Vorstellen der Uhr lässt sich nicht verhindern und ist dokumentierte Grenze.
public enum PINAttemptPolicy {
    public static let freeAttempts = 5
    /// Wartezeit nach dem 5., 6., 7. Fehlversuch; ab dem 8. gilt der letzte Wert.
    static let waitSteps: [TimeInterval] = [60, 300, 900, 3_600]

    /// Wartezeit, die nach `failedAttempts` Fehlversuchen in Folge gilt (0 = keine).
    public static func penalty(failedAttempts: Int) -> TimeInterval {
        guard failedAttempts >= freeAttempts else { return 0 }
        let index = min(failedAttempts - freeAttempts, waitSteps.count - 1)
        return waitSteps[index]
    }

    /// Reine Funktion: Der neue Startpunkt eines Neustarts wird zurückgegeben, nicht gespeichert.
    ///
    /// - Zeitpunkt fehlt trotz fälliger Wartezeit (beschädigter oder unvollständiger Zustand):
    ///   Neustart ab „jetzt" — ein Versuch wird nicht geschenkt.
    /// - „Jetzt" liegt vor dem letzten Fehlversuch (Uhr zurückgestellt): Neustart ab „jetzt".
    ///   Ohne neuen Startpunkt müsste der Nutzer die zurückgedrehte Zeit mitabwarten.
    public static func decision(
        failedAttempts: Int, lastFailure: Date?, now: Date
    ) -> PINAttemptDecision {
        let penalty = penalty(failedAttempts: failedAttempts)
        guard penalty > 0 else { return .allowed }
        guard let lastFailure, now >= lastFailure else {
            return .restartWait(from: now, duration: penalty)
        }
        let remaining = penalty - now.timeIntervalSince(lastFailure)
        return remaining > 0 ? .wait(remaining) : .allowed
    }
}
