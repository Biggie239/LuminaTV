import Foundation
import SwiftUI
import IPTVMetadata

/// **Was die MDBList-Seite der Einstellungen zeigt** (B-909 PR 2, Plan 8.1) — als reine Funktion aus dem
/// Verbindungszustand, damit jede Zeile der Tabelle ohne Oberfläche testbar ist (Muster
/// `TMDBSettingsPresentation`). Die Ansicht zeichnet genau die Zeilen aus `rows`.
///
/// **Nicht nur Farbe:** Hinweise tragen Symbol und Text, nie nur einen Farbton.
struct MDBListSettingsPresentation: Equatable {
    let status: MDBListConnectionStatus
    /// Nur im Zustand „abgelehnt“: Der Nutzer hat „Neuen Schlüssel eingeben“ gewählt. Auf dem Apple TV auch
    /// im Zustand „nicht verbunden“: Der Nutzer hat „Am Gerät eingeben“ gewählt.
    var isEnteringNewKey = false
    var platform = Platform.phone

    /// iPhone/iPad (Schlüssel eintippen, über iCloud geteilt) oder Apple TV (zwei Wege, gerätelokal — B-909 PR 4).
    enum Platform: Equatable {
        case phone
        case tv
    }

    enum Row: Hashable {
        /// Zwei Sätze: was erscheint wo und welche Daten gehen an MDBList.
        case explanation
        /// Link „Schlüssel bei MDBList holen“.
        case keyLink
        case keyField
        case connectButton
        /// „Verbunden als ‹Name›“ (ohne Namen: „Verbunden“).
        case account(username: String?)
        case quota(remaining: Int, limit: Int)
        /// Pause mit Uhrzeit des Rücksetzens — kein Fehler.
        case pause(until: Date, isDailyLimit: Bool)
        case sharingHint
        case rejectedNotice
        case enterNewKeyButton
        /// Nur Apple TV: „Vom iPhone übertragen“ (QR-Kopplung).
        case transferButton
        /// Nur Apple TV: „Am Gerät eingeben“.
        case enterOnDeviceButton
        case disconnectButton
        case unavailableNotice
    }

    var rows: [Row] {
        switch status {
        case .notConnected:
            if platform == .tv, !isEnteringNewKey {
                return [.explanation, .keyLink, .transferButton, .enterOnDeviceButton]
            }
            return [.explanation, .keyLink, .keyField, .connectButton]
        case .unavailable:
            // Keine Aussage über den Schlüssel: nichts anbieten, was schreiben oder löschen könnte.
            return [.unavailableNotice]
        case .rejected:
            var rows: [Row] = [.rejectedNotice]
            if isEnteringNewKey {
                rows += [.keyLink, .keyField, .connectButton]
            } else {
                rows.append(.enterNewKeyButton)
                if platform == .tv { rows.append(.transferButton) }
            }
            rows.append(.disconnectButton)
            return rows
        case let .connected(username, quota, pausedUntil, isDailyLimit):
            var rows: [Row] = [.account(username: username)]
            if let quota { rows.append(.quota(remaining: quota.remaining, limit: quota.limit)) }
            if let pausedUntil {
                rows.append(.pause(until: pausedUntil, isDailyLimit: isDailyLimit))
            } else if let quota, quota.remaining == 0 {
                // Ausgeschöpft, aber ohne gespeicherte Server-Pause (etwa nach dem kostenlosen Kontoabruf):
                // der Tageshinweis mit der Rücksetzzeit des Kontingents (Plan 8.1). `status`
                // liefert nur ein noch gültiges Kontingent.
                rows.append(.pause(until: quota.resetAt, isDailyLimit: true))
            }
            rows += [.sharingHint, .disconnectButton]
            return rows
        }
    }

    /// Der Zustand rechts in der Zeile „MDBList“ in der „Mediathek“.
    enum OverviewValue: Equatable {
        case notConnected
        case account(String)
        case connected
        case rejected
        case unavailable
    }

    static func overviewValue(for status: MDBListConnectionStatus) -> OverviewValue {
        switch status {
        case .notConnected: .notConnected
        case .unavailable: .unavailable
        case .rejected: .rejected
        case .connected(let username, _, _, _):
            if let username, !username.isEmpty { .account(username) } else { .connected }
        }
    }
}

/// **Meldungen unter dem Eingabefeld** je Ausgang von `connect`/`disconnect` (Plan 8.1).
enum MDBListSettingsMessage: Equatable {
    case invalidInput
    case invalidKey
    case accountRejected
    /// `until` ist `nil`, wenn kein Zeitpunkt bekannt ist.
    case rateLimited(until: Date?, isDailyLimit: Bool)
    case unreachable
    case storageFailed
    case resetInProgress
    case disconnectFailed

    /// `nil`, wo nichts zu zeigen ist: bei Erfolg (die Seite zeigt den neuen Zustand) und bei
    /// `superseded` (ein neuerer Vorgang gilt; diese Antwort ist überholt).
    init?(_ outcome: MDBListConnectOutcome) {
        switch outcome {
        case .connected, .superseded: return nil
        case .invalidInput: self = .invalidInput
        case .invalidKey: self = .invalidKey
        case .accountRejected: self = .accountRejected
        case let .rateLimited(until, isDailyLimit): self = .rateLimited(until: until, isDailyLimit: isDailyLimit)
        case .unreachable: self = .unreachable
        case .storageFailed: self = .storageFailed
        case .resetInProgress: self = .resetInProgress
        }
    }

    /// `nil` bei Erfolg.
    init?(_ outcome: MDBListDisconnectOutcome) {
        switch outcome {
        case .disconnected: return nil
        case .failed: self = .disconnectFailed
        case .resetInProgress: self = .resetInProgress
        }
    }

    /// Nur ein Erreichbarkeitsfehler bietet „Erneut versuchen“ an (nichts wurde gespeichert).
    var offersRetry: Bool { self == .unreachable }
}

/// Uhrzeit eines Rücksetzens bzw. Pausenendes. Liegt sie nicht am selben Tag, steht das Datum dabei
/// (das Tageskontingent setzt um Mitternacht UTC zurück, das kann am nächsten Tag liegen).
enum MDBListTimeText {
    static func string(for date: Date, now: Date, calendar: Calendar = .current, locale: Locale = .current) -> String {
        var style: Date.FormatStyle = calendar.isDate(date, inSameDayAs: now)
            ? .dateTime.hour().minute()
            : .dateTime.day().month(.abbreviated).hour().minute()
        style.locale = locale
        style.calendar = calendar
        style.timeZone = calendar.timeZone
        return date.formatted(style)
    }
}

extension MDBListSettingsMessage {
    /// Der Wortlaut der Meldung (de/en über den String-Katalog). Eine Zeichenkette statt eines `Text`, weil auch
    /// die Kopplung auf dem Apple TV sie braucht (`PairingApplyFailure.message`); iPhone und Apple TV zeigen
    /// damit dieselben Sätze. `now` nur für die Uhrzeit-Auswahl (gleicher Tag oder mit Datum).
    func localizedText(now: Date = Date()) -> String {
        switch self {
        case .invalidInput: String(localized: "Bitte gib einen gültigen Schlüssel ein.")
        case .invalidKey: String(localized: "Dieser Schlüssel ist ungültig.")
        case .accountRejected: String(localized: "MDBList lehnt diesen Schlüssel ab.")
        case .rateLimited(let until?, let isDailyLimit): Self.rateLimitedText(until: until, isDailyLimit: isDailyLimit, now: now)
        case .rateLimited(nil, _): String(localized: "MDBList nimmt gerade keine weiteren Abrufe an. Bitte versuche es später erneut.")
        case .unreachable: String(localized: "MDBList ist gerade nicht erreichbar.")
        case .storageFailed: String(localized: "Der Schlüssel konnte nicht im Schlüsselbund gespeichert werden.")
        case .resetInProgress: String(localized: "Gerade läuft ein Zurücksetzen. Versuche es danach erneut.")
        case .disconnectFailed: String(localized: "MDBList konnte nicht getrennt werden. Versuche es erneut.")
        }
    }

    /// „Weitere Abrufe ab ‹Uhrzeit›“ — Tageskontingent oder kurze Pause.
    static func rateLimitedText(until: Date, isDailyLimit: Bool, now: Date = Date()) -> String {
        let time = MDBListTimeText.string(for: until, now: now)
        if isDailyLimit {
            return String(localized: "Das Tageskontingent ist aufgebraucht. Weitere Abrufe ab \(String(time)).")
        }
        return String(localized: "MDBList nimmt gerade keine weiteren Abrufe an. Weitere Abrufe ab \(String(time)).")
    }
}
