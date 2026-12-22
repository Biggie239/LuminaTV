import Foundation

/// Wie der Anbieter einen Zugang einstuft (B-892). Geschlossen, damit jeder Aufrufer alle drei
/// Fälle behandeln muss.
public enum XtreamAccountStanding: Sendable, Equatable {
    case active
    case expired
    case rejected
}

/// Liest `exp_date` aus der Anmeldeantwort (B-892).
///
/// Panels senden Unix-Sekunden als Text oder Zahl, manchmal mit Nachkommastellen. `nil`, leer,
/// `"0"`, `"null"`, Text, negative Werte und alles vor dem Jahr 2000 heißen **unbekannt** — dann
/// zeigt die App nichts, statt ein erfundenes Datum. Werte ab 10^11 gelten als Millisekunden
/// (10^11 Sekunden lägen im Jahr 5138). Datumstext wie `2026-12-31` wird bewusst nicht geraten.
public enum XtreamExpiry {
    /// 2000-01-01T00:00:00Z — alles davor ist ein Platzhalter des Panels, kein Ablaufdatum.
    static let earliestPlausible: TimeInterval = 946_684_800
    static let millisecondThreshold: Double = 100_000_000_000

    public static func date(fromRaw raw: String?) -> Date? {
        guard let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines),
              !trimmed.isEmpty,
              let value = Double(trimmed), value.isFinite
        else { return nil }
        let seconds = value >= millisecondThreshold ? value / 1000 : value
        guard seconds >= earliestPlausible else { return nil }
        return Date(timeIntervalSince1970: seconds.rounded(.down))
    }
}

extension XtreamUserInfo {
    /// Das Ablaufdatum laut Anbieter, `nil` = unbekannt oder unbefristet.
    public var expiresAt: Date? { XtreamExpiry.date(fromRaw: expDate) }

    /// Testzugang laut Anbieter (`is_trial` `1` oder `true`). Alles andere heißt: kein Testzugang.
    public var isTrialAccount: Bool {
        switch isTrial?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "1", "true": true
        default: false
        }
    }

    /// Einstufung in fester Reihenfolge:
    /// 1. `status` „Expired" → abgelaufen, gleich was `auth` sagt (manche Panels melden `auth 1`).
    /// 2. `auth == 1` → aktiv, auch bei vergangenem Datum — der Anbieter sagt aktiv, die Geräteuhr
    ///    kann falsch gehen.
    /// 3. `auth != 1` und Ablaufdatum erreicht → abgelaufen.
    /// 4. sonst → abgelehnt.
    public func standing(now: Date = .now) -> XtreamAccountStanding {
        if status?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == "expired" {
            return .expired
        }
        if auth == 1 { return .active }
        if let expiresAt, expiresAt <= now { return .expired }
        return .rejected
    }
}
