import Foundation
import Testing
import IPTVModels
@testable import IPTVSync
@testable import IPTVDownloads

/// Die Erste-Byte-Frist als Skript (B-676 PR A).
///
/// **`fire()` kehrt erst zurück, wenn die Behandlung der abgelaufenen Frist vollständig durch ist.**
/// Genau daran hängt jede negative Zusage dieser Suite: „Der Transfer wurde NICHT abgebrochen" ist
/// ohne diesen Ankerpunkt keine Beobachtung, sondern ein Rennen. Ein zeitbasierter Ersatz war in
/// diesem Projekt schon einmal eine teure Flackerquelle (B-610).
///
/// Als Klasse mit Schloss statt als Aktor, weil `schedule` synchron einen Griff zurückgeben muss —
/// der Coordinator schärft die Überwachung innerhalb seines eigenen Aktors, ohne ihn freizugeben.
final class DeadlineSchedulerFake: DownloadDeadlineScheduling, @unchecked Sendable {
    private let lock = NSLock()
    private var pending: [UUID: @Sendable () async -> Void] = [:]
    private var armed = 0
    private var lastDuration: TimeInterval?

    /// Wie oft eine Frist überhaupt geschärft wurde — die Zahl belegt den **Zuschnitt** der Regel
    /// (nur Mobilfunk-Sitzung, nur teure Netzlage), nicht bloß ihr Ergebnis.
    var armedCount: Int { lock.withLock { armed } }

    /// Wie viele Fristen JETZT noch scharf sind. `armedCount` zählt kumulativ und kann eine
    /// abbestellte Frist nicht von einer laufenden unterscheiden — genau das braucht der Test zum
    /// Abbestellen überflüssiger Wiederanläufe (B-681).
    var pendingCount: Int { lock.withLock { pending.count } }
    var lastArmedDuration: TimeInterval? { lock.withLock { lastDuration } }

    func schedule(
        after duration: TimeInterval, _ body: @escaping @Sendable () async -> Void
    ) -> DownloadDeadlineHandle {
        let id = UUID()
        lock.withLock {
            pending[id] = body
            armed += 1
            lastDuration = duration
        }
        return DownloadDeadlineHandle { [weak self] in self?.forget(id) }
    }

    private func forget(_ id: UUID) {
        lock.withLock { _ = pending.removeValue(forKey: id) }
    }

    /// Nimmt fällige Fristen vom Scheduler, ohne sie auszuführen. Das ist der Callback, dessen
    /// Schlaf schon vorbei ist und der noch vor der Tür des Aktors wartet — `cancel()` erreicht
    /// ihn nicht mehr.
    func detachPending() -> [@Sendable () async -> Void] {
        lock.withLock {
            let bodies = Array(pending.values)
            pending = [:]
            return bodies
        }
    }

    /// Lässt zuvor abgelöste Fristen nachträglich eintreten — der verspätete Callback.
    func fireDetached(_ bodies: [@Sendable () async -> Void]) async {
        for body in bodies { await body() }
    }

    /// Lässt jede noch scharfe Frist ablaufen.
    func fire() async {
        await fireDetached(detachPending())
    }
}
