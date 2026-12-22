import Foundation
import IPTVModels

/// Zeitquellen des MDBList-Zugangs (B-909) — alle injizierbar, damit Tests ohne echte Wartezeit laufen.
struct MDBListClock: Sendable {
    /// Wanduhr (für gespeicherte Zeitpunkte und das UTC-Tageskonto).
    var wall: @Sendable () -> Date
    /// Monotone Zeit in Sekunden ab einem beliebigen Ursprung (für Fristen im laufenden Prozess).
    var monotonic: @Sendable () -> TimeInterval
    var sleep: @Sendable (TimeInterval) async throws -> Void

    static let live = MDBListClock(
        wall: { Date() },
        monotonic: {
            let parts = origin.duration(to: ContinuousClock.now).components
            return TimeInterval(parts.seconds) + TimeInterval(parts.attoseconds) / 1e18
        },
        sleep: { seconds in try await Task.sleep(for: .seconds(max(0, seconds))) }
    )

    private static let origin = ContinuousClock.now
}

/// Eine vom Server verhängte Pause (`429`). Wird als Wanduhrzeit gespeichert, damit sie einen Neustart
/// übersteht; im laufenden Prozess gilt dagegen die monotone Frist (`MDBListService`).
struct MDBListServerPause: Codable, Equatable, Sendable {
    var until: Date
    /// Zeitpunkt des Setzens — Anker für den Uhr-Rücksprung und den 24-Stunden-Deckel.
    var setAt: Date
    /// Nur wenn zum `429` ein Kontingentstand (Reset-Kopfzeile) mitkam.
    var isDailyLimit: Bool
}

/// Was der Zugang über **einen** Schlüssel weiß. Gehört zu genau einem Abdruck: Ein Zustand für einen
/// anderen Abdruck wird ignoriert und beim nächsten Schreiben ersetzt. **Nie der Schlüssel selbst.**
struct MDBListAccountState: Codable, Equatable, Sendable {
    var fingerprint: String
    var username: String?
    var quota: MDBListQuota?
    var pause: MDBListServerPause?
    /// MDBList hat den Schlüssel abgelehnt (`401`, am Konto auch `403`).
    var isRejected = false

    init(fingerprint: String) {
        self.fingerprint = fingerprint
    }
}

/// Ablage des Kontozustands in `UserDefaults` — ein Schlüssel, kodiert. Wird beim Trennen gelöscht und
/// übersteht das quellenbezogene Aufräumen (`SourceScopedDefaultsReset.preservedKeys`).
///
/// **Schreiben nur in einem zugelassenen Abschnitt von `MDBListService`** (`performGuardedWrite`): Dort
/// ist die Reset-Zusage über den Block getragen, nicht über ein einzelnes Gate je Schreibaufruf — sonst könnte
/// eine Sperre mitten im Abschnitt einzelne Schreibvorgänge verschlucken und den Zustand halb lassen.
enum MDBListAccountStateStorage {
    static let key = "mdblistAccountState"

    static func read(defaults: UserDefaults) -> MDBListAccountState? {
        guard let data = defaults.data(forKey: key) else { return nil }
        return try? JSONDecoder().decode(MDBListAccountState.self, from: data)
    }

    static func write(_ state: MDBListAccountState, defaults: UserDefaults) {
        guard let data = try? JSONEncoder().encode(state) else { return }
        defaults.set(data, forKey: key)
    }

    static func remove(defaults: UserDefaults) {
        defaults.removeObject(forKey: key)
    }
}

/// Tageszähler der Titelabrufe dieses Geräts (UTC-Tag). Übersteht „MDBList trennen“, sonst begänne der
/// Gerätedeckel nach jedem Trennen neu.
struct MDBListDayCounter: Equatable, Sendable {
    static let key = "mdblistDayCounter"

    /// Tage seit 1970-01-01 UTC.
    var day: Int
    var count: Int

    static func utcDay(of date: Date) -> Int {
        Int((date.timeIntervalSince1970 / 86_400).rounded(.down))
    }

    /// Der Zähler beginnt neu, sobald der heutige Tag **größer** ist als der gespeicherte. Liegt der
    /// gespeicherte Tag in der Zukunft (Uhr zurückgestellt), bleibt der Zähler stehen.
    func effectiveCount(on today: Int) -> Int {
        today > day ? 0 : count
    }

    func incremented(on today: Int) -> MDBListDayCounter {
        today > day ? MDBListDayCounter(day: today, count: 1) : MDBListDayCounter(day: day, count: count + 1)
    }

    static func read(defaults: UserDefaults) -> MDBListDayCounter? {
        guard let raw = defaults.dictionary(forKey: key),
              let day = raw["day"] as? Int, let count = raw["count"] as? Int, count >= 0
        else { return nil }
        return MDBListDayCounter(day: day, count: count)
    }

    func write(defaults: UserDefaults) {
        // Nur in einem zugelassenen Abschnitt von `MDBListService` (siehe `MDBListAccountStateStorage`).
        defaults.set(["day": day, "count": count], forKey: Self.key)
    }
}

extension MDBListQuota {
    /// Führt zwei Stände unabhängig von der Eintreffreihenfolge zusammen: das spätere `resetAt` gewinnt;
    /// bei gleichem `resetAt` das kleinere `remaining`.
    static func merged(_ existing: MDBListQuota?, _ incoming: MDBListQuota?) -> MDBListQuota? {
        guard let existing else { return incoming }
        guard let incoming else { return existing }
        if incoming.resetAt != existing.resetAt { return incoming.resetAt > existing.resetAt ? incoming : existing }
        return incoming.remaining < existing.remaining ? incoming : existing
    }
}
