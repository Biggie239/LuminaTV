import Foundation
import IPTVModels

/// Der gerätelokale Versuchsstempel des Abrufbudgets der Trendliste (B-902 PR 6; Form des
/// früheren TheTVDB-Stempels übernommen) — unabhängig vom Inhalt der Liste. Enthält weder Schlüssel
/// noch Abdruck: Es gibt keine Ausnahme, die davon abhinge.
///
/// **Zwei getrennte Eigenschaften**: Der **Zeitanker** (`at`, `succeeded`) bestimmt nur die
/// Wartezeit nach einem Fehlschlag und darf von einer Uhr-Korrektur neu verankert werden. Das
/// **Tageskonto** (`day`, `runs`, `successes`, `recoveries`) zählt je Kalendertag, was verbraucht ist, und
/// hängt an keinem Zeitanker: Neuverankern, Uhr-Rücksprung und Zeitumstellung ändern es nicht.
struct TrendingAttemptStamp: Equatable {
    /// Höchstens so viele erfolgreiche Läufe je Kalendertag: der Tageslauf und ein Wiederherstellungslauf.
    static let maxSuccessesPerDay = 2
    /// Höchstens so viele begonnene Läufe je Kalendertag (Fehlläufe im Abstand von 6 Stunden eingeschlossen).
    static let maxRunsPerDay = 5

    /// Beginn des letzten Laufs (bzw. Zeitpunkt der Neuverankerung) — nur für die Fehlerpause.
    var at: Date
    var succeeded: Bool
    /// Beginn des Kalendertags (Grenzen des Kalenders, auch bei 23/25-Stunden-Tagen), für den das Konto gilt.
    var day: Date?
    var runs = 0
    var successes = 0
    /// Wiederherstellungsläufe (B-828) des Tages; höchstens einer.
    var recoveries = 0

    /// Die Zähler des Tageskontos.
    struct Account: Equatable {
        var runs = 0
        var successes = 0
        var recoveries = 0
    }

    /// Das Konto, das für `now` gilt. Ein Konto von einem **späteren** Tag (die Uhr wurde zurückgestellt)
    /// gilt weiter — ein Rücksprung öffnet nie ein frisches Konto. Ein älteres Konto ist leer. Stempel ohne
    /// Konto (früherer Stand) lesen konservativ: ein Erfolg am selben Tag zählt als ein Lauf mit Erfolg.
    func account(on now: Date, calendar: Calendar) -> Account {
        let today = calendar.startOfDay(for: now)
        guard let day else {
            let sameDay = calendar.isDate(at, inSameDayAs: now)
            return sameDay && succeeded ? Account(runs: 1, successes: 1, recoveries: 0) : Account()
        }
        return day >= today ? Account(runs: runs, successes: successes, recoveries: recoveries) : Account()
    }

    enum Decision: Equatable {
        case run
        /// B-828: Erfolg heute, aber keine anzeigbare Liste (etwa vom System geleerter Zwischenspeicher
        /// oder Sprachwechsel) — sofortiger Lauf, **höchstens einmal je Kalendertag**. Gelingt er, sperrt er
        /// wie ein Tageserfolg bis zum nächsten Tag; scheitert er, gibt es heute keinen weiteren Lauf.
        case runRecovery
        case skip
        /// `now` liegt vor dem Zeitanker: kein Lauf, der Anker wird auf `now` gesetzt (Fehlschlag, volle
        /// Pause); das Tageskonto bleibt unberührt.
        case skipAndReanchor
    }

    /// Ob ein Lauf beginnen darf. Reine Funktion, damit sie ohne Netz prüfbar ist. **Die Tageshöchstzahlen
    /// (zwei Erfolge, fünf Läufe) gelten vor jeder Pausenregel** und vor der ersten Anfrage.
    static func decision(
        after previous: TrendingAttemptStamp?, now: Date, retryPause: TimeInterval, calendar: Calendar,
        hasDisplayableList: Bool = true
    ) -> Decision {
        guard let previous else { return .run }
        let elapsed = now.timeIntervalSince(previous.at)
        guard elapsed >= 0 else { return .skipAndReanchor }
        let account = previous.account(on: now, calendar: calendar)
        if account.runs >= maxRunsPerDay || account.successes >= maxSuccessesPerDay { return .skip }
        if account.successes >= 1 {
            if hasDisplayableList || account.recoveries >= 1 { return .skip }
            return .runRecovery
        }
        if previous.succeeded { return .run }
        return elapsed >= retryPause ? .run : .skip
    }

    /// Der Stempel, der **vor der ersten Anfrage** geschrieben wird: Zeitanker auf `now` als Fehlschlag,
    /// Konto um einen Lauf (und gegebenenfalls die Wiederherstellung) erhöht.
    static func booking(
        after previous: TrendingAttemptStamp?, now: Date, recovery: Bool, calendar: Calendar
    ) -> TrendingAttemptStamp {
        let account = previous?.account(on: now, calendar: calendar) ?? Account()
        let today = calendar.startOfDay(for: now)
        let accountDay = previous?.day.map { max($0, today) } ?? today
        return TrendingAttemptStamp(
            at: now, succeeded: false, day: accountDay, runs: account.runs + 1,
            successes: account.successes, recoveries: account.recoveries + (recovery ? 1 : 0)
        )
    }

    /// Dasselbe Konto mit neuem Zeitanker (Uhr-Korrektur): nur die Wartezeit ändert sich.
    func reanchored(at now: Date, calendar: Calendar) -> TrendingAttemptStamp {
        let account = account(on: now, calendar: calendar)
        let today = calendar.startOfDay(for: now)
        return TrendingAttemptStamp(
            at: now, succeeded: false, day: day.map { max($0, today) } ?? today, runs: account.runs,
            successes: account.successes, recoveries: account.recoveries
        )
    }

    /// Der Lauf ist gelungen.
    mutating func markSucceeded() {
        succeeded = true
        successes += 1
    }

    static func read(from defaults: UserDefaults, key: String) -> TrendingAttemptStamp? {
        guard let raw = defaults.dictionary(forKey: key),
              let at = raw["at"] as? Date,
              let succeeded = raw["ok"] as? Bool
        else { return nil }
        return TrendingAttemptStamp(
            at: at, succeeded: succeeded, day: raw["day"] as? Date, runs: raw["runs"] as? Int ?? 0,
            successes: raw["wins"] as? Int ?? 0, recoveries: raw["rec"] as? Int ?? 0
        )
    }

    func write(to defaults: UserDefaults, key: String) {
        var raw: [String: Any] = ["at": at, "ok": succeeded, "runs": runs, "wins": successes, "rec": recoveries]
        if let day { raw["day"] = day }
        ResetGate.writeUnlessResetting(raw, forKey: key, defaults: defaults)
    }
}
