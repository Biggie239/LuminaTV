import Foundation
import Synchronization

/// Höchstens ein Reset gleichzeitig.
///
/// Zwei `run()` teilen sich das Ergebnis — Erfolg oder Fehler. `abandon()` und das Notlöschen
/// (`AppResetEmergencyWipe`) teilen sich nichts: Es wartet, bis es selbst besitzt, und ein wartendes `run()` läuft danach
/// wirklich, statt den Erfolg des Aufgebens zu erben. Tests bekommen eine eigene Instanz.
public final class AppResetRunLock: Sendable {
    enum Kind: Sendable {
        case run
        case abandon
        /// B-886: Das Notlöschen. Exklusiv wie `abandon`; es teilt sich nie ein Ergebnis und erbt
        /// keines — ein wartender `run()` läuft danach wirklich und weist einen noch markierten
        /// Zettel selbst ab.
        case emergencyWipe
    }

    enum Ticket: Sendable {
        case run
        case join(Result<Void, AppResetError>)
    }

    public static let shared = AppResetRunLock()

    private struct Waiter: Sendable {
        let kind: Kind
        let continuation: CheckedContinuation<Ticket, Never>
    }

    private struct Resume: Sendable {
        let ticket: Ticket
        let continuation: CheckedContinuation<Ticket, Never>
    }

    private struct State {
        var occupied = false
        var holder: Kind?
        var waiters: [Waiter] = []
    }

    private let state = Mutex(State())

    public init() {}

    var testOccupied: Bool { state.withLock { $0.occupied } }
    var testWaiterCount: Int { state.withLock { $0.waiters.count } }

    func acquire(as kind: Kind) async -> Ticket {
        await withCheckedContinuation { continuation in
            state.withLock { current in
                if current.occupied {
                    current.waiters.append(Waiter(kind: kind, continuation: continuation))
                } else {
                    current.occupied = true
                    current.holder = kind
                    continuation.resume(returning: .run)
                }
            }
        }
    }

    func release(result: Result<Void, AppResetError>, as kind: Kind) {
        let resumes: [Resume] = state.withLock { current in
            let waiters = current.waiters
            current.waiters = []

            var out: [Resume] = []
            var leftover: [Waiter] = []
            for waiter in waiters {
                if kind == .run, waiter.kind == .run {
                    out.append(Resume(ticket: .join(result), continuation: waiter.continuation))
                } else {
                    leftover.append(waiter)
                }
            }

            if let next = leftover.first {
                current.occupied = true
                current.holder = next.kind
                out.append(Resume(ticket: .run, continuation: next.continuation))
                current.waiters = Array(leftover.dropFirst())
            } else {
                current.occupied = false
                current.holder = nil
            }
            return out
        }
        for item in resumes {
            item.continuation.resume(returning: item.ticket)
        }
    }
}
