import Foundation
import IPTVSync

/// Das gemeinsame Abfragebudget **je Konto** (B-859, Messbudget-Regel B-664): Alle Quellen eines
/// Kontos — Playlist- und Xtream-Fassung — laufen durch denselben Schalter, nicht jede für sich.
///
/// **Die Regeln (Nutzerentscheid 2026-11-03):**
/// - Gleichzeitige Abfragen desselben Kontos teilen sich eine (Zwillinge fragen nie parallel).
/// - Mindestens 2 Sekunden zwischen zwei Abfragen; eine zu frühe Anfrage bekommt den letzten
///   brauchbaren Wert zurück, statt zu warten oder zu fragen.
/// - Höchstens 5 Abfragen je Wiedergabestart (`beginStart` setzt den Zähler zurück).
/// - Nach einer Sperr-Antwort (403/429), HTML oder leerer Antwort 10 Minuten lang **keine Anfrage**
///   — der Anbieter drosselt, und jede weitere Anfrage verlängerte die Lage.
///
/// Die Zeit kommt von außen, damit die Regeln mit einer virtuellen Uhr prüfbar sind.
public actor ConnectionLimitBudget {
    /// Was der Schalter einer Anfrage antwortet.
    public enum Outcome: Sendable, Equatable {
        /// Eine Abfrage lief (oder wurde mitgenutzt) und lieferte diesen Wert.
        case reading(ConnectionLimitReading)
        /// Eine Abfrage lief und scheiterte; der Fall ist geschlossen und geheimnisfrei.
        case failed(ConnectionLimitProbeError)
        /// Es ging keine Anfrage hinaus (Mindestabstand, Startbudget oder Pause). Der letzte
        /// brauchbare Wert dieses Kontos, falls es einen gibt.
        case suppressed(last: ConnectionLimitReading?)
    }

    private struct Account {
        var lastReading: ConnectionLimitReading?
        var lastProbeAt: Date?
        var blockedUntil: Date?
        var probesThisStart = 0
        var inFlight: Task<Result<ConnectionLimitReading, ConnectionLimitProbeError>, Never>?
    }

    public static let minimumInterval: TimeInterval = 2
    public static let maximumProbesPerStart = 5
    public static let cooldown: TimeInterval = 10 * 60

    private let now: @Sendable () -> Date
    private var accounts: [String: Account] = [:]

    public init(now: @escaping @Sendable () -> Date = { Date() }) {
        self.now = now
    }

    /// Ein neuer Wiedergabestart: Das Startbudget dieses Kontos beginnt von vorn. Pause und
    /// Mindestabstand gelten weiter.
    public func beginStart(account: String) {
        accounts[account, default: Account()].probesThisStart = 0
    }

    /// Fragt, ob eine Abfrage hinausgehen darf, und führt sie dann aus.
    public func read(
        account: String,
        probe: @escaping @Sendable () async -> Result<ConnectionLimitReading, ConnectionLimitProbeError>
    ) async -> Outcome {
        var entry = accounts[account, default: Account()]
        if let running = entry.inFlight {
            return Self.outcome(of: await running.value)
        }
        let moment = now()
        if let blockedUntil = entry.blockedUntil, moment < blockedUntil {
            return .suppressed(last: entry.lastReading)
        }
        if let last = entry.lastProbeAt, moment.timeIntervalSince(last) < Self.minimumInterval {
            return .suppressed(last: entry.lastReading)
        }
        guard entry.probesThisStart < Self.maximumProbesPerStart else {
            return .suppressed(last: entry.lastReading)
        }
        entry.probesThisStart += 1
        entry.lastProbeAt = moment
        let task = Task { await probe() }
        entry.inFlight = task
        accounts[account] = entry

        let result = await task.value
        var finished = accounts[account, default: Account()]
        finished.inFlight = nil
        switch result {
        case let .success(reading):
            finished.lastReading = reading
            finished.blockedUntil = nil
        case let .failure(error):
            // Sperr-Antwort oder unbrauchbare Antwort (HTML, leer): Der Anbieter drosselt.
            if error == .blocked || error == .badResponse {
                finished.blockedUntil = now().addingTimeInterval(Self.cooldown)
            }
        }
        accounts[account] = finished
        return Self.outcome(of: result)
    }

    private static func outcome(
        of result: Result<ConnectionLimitReading, ConnectionLimitProbeError>
    ) -> Outcome {
        switch result {
        case let .success(reading): .reading(reading)
        case let .failure(error): .failed(error)
        }
    }
}
