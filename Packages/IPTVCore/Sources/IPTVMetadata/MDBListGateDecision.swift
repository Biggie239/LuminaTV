import Foundation

/// Warum der gemeinsame Zugang einen Abruf nicht startet. Geschlossene Menge, keine Texte — der
/// Schlüssel kommt hier nirgends vor.
public enum MDBListDenial: Error, Sendable, Equatable {
    /// MDBList hat den Schlüssel abgelehnt.
    case keyRejected
    /// Eine Server-Pause (`429`) läuft.
    case serverPause(until: Date, isDailyLimit: Bool)
    /// Dieses Gerät hat seine Titelabrufe des UTC-Tages verbraucht.
    case deviceLimit
    /// Weniger als die Reserve verbleibt laut letztem gültigem Kontingentstand — Pause bis `until`.
    case reserve(until: Date)
    /// Dieser Titel hatte kürzlich einen Fehler.
    case titleCooldown
    /// Mehrere Fehler in Folge — alle Titelabrufe pausieren.
    case generalCooldown
    /// Für diesen Titel läuft bereits ein Abruf.
    case titleInFlight
    /// Der benutzte Schlüssel ist nicht mehr der aktuelle (oder gehört zu einer früheren Verbindung).
    case staleKey
    /// Ein Reset läuft: kein Netz, keine Buchung.
    case resetInProgress
}

/// Die Zahlen des Zugangs (Plan 5) — benannte Konstanten.
enum MDBListGateRules {
    /// Titelabrufe je UTC-Tag und Gerät.
    static let deviceDailyLimit = 300
    /// Bleibt weniger übrig, ruht der Zugang bis zum Rücksetzen (lokale Stoppgrenze, keine Kontozusage).
    static let reserve = 50
    static let maxConcurrent = 2
    /// Fehlerpause je Titel.
    static let titleErrorPause: TimeInterval = 15 * 60
    static let failuresBeforeGeneralPause = 3
    /// Pause für alle Titelabrufe nach `failuresBeforeGeneralPause` Fehlern in Folge.
    static let generalErrorPause: TimeInterval = 10 * 60
    /// `429` ohne jede Zeitangabe.
    static let unspecifiedRateLimitPause: TimeInterval = 15 * 60
    /// Jede Server-Pause ist ab dem Setzen auf 24 Stunden und 5 Minuten gedeckelt.
    static let pauseCap: TimeInterval = 24 * 60 * 60 + 5 * 60
    /// Größe der Fehlerpausen-Tabelle je Titel (nur Arbeitsspeicher).
    static let titleCooldownCapacity = 200
    /// Höchstzahl gemerkter Pausen für noch nicht gespeicherte Schlüssel (Verbinden).
    static let probePauseCapacity = 8

    /// Dauer einer Server-Pause: `Retry-After`, sonst bis zum Rücksetzen des Kontingents, sonst 15
    /// Minuten; auf `pauseCap` gedeckelt. Reine Funktion.
    static func serverPauseDuration(retryAfter: TimeInterval?, resetAt: Date?, now: Date) -> TimeInterval {
        let raw: TimeInterval
        if let retryAfter, retryAfter.isFinite, retryAfter > 0 {
            raw = retryAfter
        } else if let resetAt, resetAt > now {
            raw = resetAt.timeIntervalSince(now)
        } else {
            raw = unspecifiedRateLimitPause
        }
        return min(raw, pauseCap)
    }
}

/// Die Entscheidung des Zugangs als reine Funktion: Zustand + Art + Zeit → erlaubt oder verweigert.
enum MDBListGateDecision {
    enum Kind: Sendable, Equatable {
        case title
        case account
    }

    struct Inputs: Sendable {
        var kind: Kind
        var now: Date
        var isRejected = false
        /// Restdauer einer laufenden Server-Pause, `nil` ohne Pause.
        var serverPauseRemaining: TimeInterval?
        var serverPauseIsDaily = false
        /// Titelabrufe dieses Geräts am heutigen UTC-Tag.
        var dayCount = 0
        var quota: MDBListQuota?
        var titleInFlight = false
        var titleCooldownActive = false
        var generalCooldownActive = false
    }

    /// `nil` heißt erlaubt. Ein Kontoabruf zählt nie gegen den Gerätedeckel und wird weder von Reserve noch
    /// von Gerätedeckel, Ablehnung oder Fehlerpausen verweigert — nur von einer laufenden Server-Pause.
    static func denial(for inputs: Inputs) -> MDBListDenial? {
        if let remaining = inputs.serverPauseRemaining, remaining > 0 {
            return .serverPause(until: inputs.now.addingTimeInterval(remaining), isDailyLimit: inputs.serverPauseIsDaily)
        }
        guard inputs.kind == .title else { return nil }
        if inputs.isRejected { return .keyRejected }
        if inputs.dayCount >= MDBListGateRules.deviceDailyLimit { return .deviceLimit }
        if let quota = inputs.quota, quota.resetAt > inputs.now, quota.remaining < MDBListGateRules.reserve {
            return .reserve(until: quota.resetAt)
        }
        if inputs.titleInFlight { return .titleInFlight }
        if inputs.titleCooldownActive { return .titleCooldown }
        if inputs.generalCooldownActive { return .generalCooldown }
        return nil
    }
}
