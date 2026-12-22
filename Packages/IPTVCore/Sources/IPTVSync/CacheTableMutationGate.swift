import Foundation
import Synchronization

/// Prozessweites Leser-/Schreiber-Tor für die lokalen Cache-Tabellen.
///
/// Normale Importe und asynchrone Heiler halten eine gemeinsame Sperre und bleiben damit
/// untereinander parallel. Die Waisen-Erkennung nimmt kurz die exklusive Sperre: Erst wenn alle
/// laufenden Mutationen fertig sind, liest sie ihre Seiten. Der synchrone Gruppen-Heiler wartet
/// nie auf dem UI-nahen Lesepfad; ist ein Scan vorgemerkt oder aktiv, liefert er den gespeicherten
/// Stand statt selbst zu schreiben. So kann ein `fetchOffset`-Scan keine verschobenen Zeilen
/// überspringen.
final class CacheTableMutationGate: Sendable {
    struct State: Sendable {
        let activeReaders: Int
        let writerIsActive: Bool
        let waitingReaders: Int
        let waitingWriters: Int
    }

    private struct Waiter {
        let id: UUID
        let continuation: CheckedContinuation<Void, any Error>
    }

    private struct GateState {
        var activeReaders = 0
        var writerIsActive = false
        var waitingReaders: [Waiter] = []
        var waitingWriters: [Waiter] = []
        /// Ein Abbruch kann genau zwischen dem Aktivieren des Handlers und dem Einreihen liegen.
        /// Die Kennung hält dieses Fenster fest, damit der anschließende Einreih-Schritt den
        /// Wartenden sofort mit `CancellationError` fortsetzt statt ihn zu verlieren.
        var cancelledWaiters: Set<UUID> = []
    }

    static let shared = CacheTableMutationGate()

    private let state = Mutex(GateState())

    #if DEBUG
    /// Prüfnaht (nur Tests): läuft in `waitForAccess` **vor** dem Einreihen, also genau zwischen der fehlgeschlagenen
    /// Sofortprüfung und dem Einreihen. Ein Test gibt hier den letzten Halter frei.
    private let beforeEnqueue: (@Sendable () -> Void)?

    init(beforeEnqueue: (@Sendable () -> Void)? = nil) { self.beforeEnqueue = beforeEnqueue }
    #endif

    static func withSharedAccess<T>(
        on gate: CacheTableMutationGate = .shared,
        isolation: isolated (any Actor)? = #isolation,
        _ work: () async throws -> T
    ) async throws -> T {
        try await gate.acquireShared()
        do {
            try Task.checkCancellation()
            let value = try await work()
            gate.releaseShared()
            return value
        } catch {
            gate.releaseShared()
            throw error
        }
    }

    static func withExclusiveAccess<T>(
        on gate: CacheTableMutationGate = .shared,
        isolation: isolated (any Actor)? = #isolation,
        _ work: () async throws -> T
    ) async throws -> T {
        try await gate.acquireExclusive()
        do {
            try Task.checkCancellation()
            let value = try await work()
            gate.releaseExclusive()
            return value
        } catch {
            gate.releaseExclusive()
            throw error
        }
    }

    /// Für synchrone, UI-nahe Heiler: Nie einen Thread blockieren. Ein vorgemerkter exklusiver
    /// Scan erhält Vorrang; der Heiler lässt seine idempotente Mutation dann aus.
    func tryWithSharedAccess<T>(_ work: () throws -> T) rethrows -> T? {
        guard tryAcquireShared() else { return nil }
        defer { releaseShared() }
        return try work()
    }

    func acquireShared() async throws {
        try Task.checkCancellation()
        guard !tryAcquireShared() else { return }
        try await waitForAccess(mode: .shared)
    }

    func acquireExclusive() async throws {
        try Task.checkCancellation()
        let acquired = state.withLock { state in
            guard !state.writerIsActive, state.activeReaders == 0 else { return false }
            state.writerIsActive = true
            return true
        }
        guard !acquired else { return }
        try await waitForAccess(mode: .exclusive)
    }

    private enum AccessMode { case shared, exclusive }

    private enum EnqueueOutcome { case granted, queued, cancelled }

    private func waitForAccess(mode: AccessMode) async throws {
        let waiterID = UUID()
        #if DEBUG
        beforeEnqueue?()
        #endif
        try await withTaskCancellationHandler(operation: {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
                let outcome = enqueueOrGrant(waiterID: waiterID, mode: mode, continuation: continuation)
                switch outcome {
                case .cancelled: continuation.resume(throwing: CancellationError())
                case .granted: continuation.resume()
                case .queued: break
                }
            }
        }, onCancel: {
            cancelWaiter(waiterID, mode: mode)
        })

        // `release…` vergibt den Platz direkt vor dem Resume. Ein Abbruch in genau diesem Rennen
        // muss ihn wieder freigeben, sonst bliebe ein Leserzähler bzw. die exklusive Sperre hängen.
        if Task.isCancelled {
            _ = state.withLock { $0.cancelledWaiters.remove(waiterID) }
            switch mode {
            case .shared: releaseShared()
            case .exclusive: releaseExclusive()
            }
            throw CancellationError()
        }
    }

    /// Prüfen, ob der Platz inzwischen frei ist, und Einreihen: **ein** Mutex-Abschnitt. Gibt der letzte Halter nach der
    /// Sofortprüfung frei, sieht seine Freigabe sonst eine leere Schlange, und der Wartende hinge bis zur nächsten Freigabe.
    /// Dieselben Regeln wie die Sofortprüfung (ein Leser nie vor einem wartenden Schreiber).
    private func enqueueOrGrant(
        waiterID: UUID, mode: AccessMode, continuation: CheckedContinuation<Void, any Error>
    ) -> EnqueueOutcome {
        state.withLock { state in
            guard state.cancelledWaiters.remove(waiterID) == nil else { return .cancelled }
            switch mode {
            case .shared where !state.writerIsActive && state.waitingWriters.isEmpty:
                state.activeReaders += 1
                return .granted
            case .exclusive where !state.writerIsActive && state.activeReaders == 0:
                state.writerIsActive = true
                return .granted
            default:
                let waiter = Waiter(id: waiterID, continuation: continuation)
                if mode == .shared { state.waitingReaders.append(waiter) } else { state.waitingWriters.append(waiter) }
                return .queued
            }
        }
    }

    private func cancelWaiter(_ waiterID: UUID, mode: AccessMode) {
        let cancelled = state.withLock { state -> (continuation: CheckedContinuation<Void, any Error>?, readers: [CheckedContinuation<Void, any Error>]) in
            let queue: WritableKeyPath<GateState, [Waiter]>
            switch mode {
            case .shared: queue = \GateState.waitingReaders
            case .exclusive: queue = \GateState.waitingWriters
            }
            guard let index = state[keyPath: queue].firstIndex(where: { $0.id == waiterID }) else {
                state.cancelledWaiters.insert(waiterID)
                return (nil, [])
            }
            let continuation = state[keyPath: queue].remove(at: index).continuation
            guard mode == .exclusive,
                  !state.writerIsActive,
                  state.activeReaders == 0,
                  state.waitingWriters.isEmpty else {
                return (continuation, [])
            }
            let readers = state.waitingReaders.map(\.continuation)
            state.waitingReaders.removeAll()
            state.activeReaders += readers.count
            return (continuation, readers)
        }
        cancelled.continuation?.resume(throwing: CancellationError())
        for reader in cancelled.readers { reader.resume() }
    }

    private func tryAcquireShared() -> Bool {
        state.withLock { state in
            guard !state.writerIsActive, state.waitingWriters.isEmpty else { return false }
            state.activeReaders += 1
            return true
        }
    }

    func releaseShared() {
        let next = state.withLock { state -> (writer: CheckedContinuation<Void, any Error>?, readers: [CheckedContinuation<Void, any Error>]) in
            state.activeReaders -= 1
            guard state.activeReaders == 0 else { return (nil, []) }
            if !state.waitingWriters.isEmpty {
                state.writerIsActive = true
                return (state.waitingWriters.removeFirst().continuation, [])
            }
            let readers = state.waitingReaders.map(\.continuation)
            state.waitingReaders.removeAll()
            state.activeReaders += readers.count
            return (nil, readers)
        }
        next.writer?.resume()
        for reader in next.readers { reader.resume() }
    }

    func releaseExclusive() {
        let next = state.withLock { state -> (writer: CheckedContinuation<Void, any Error>?, readers: [CheckedContinuation<Void, any Error>]) in
            state.writerIsActive = false
            if !state.waitingWriters.isEmpty {
                state.writerIsActive = true
                return (state.waitingWriters.removeFirst().continuation, [])
            }
            let readers = state.waitingReaders.map(\.continuation)
            state.waitingReaders.removeAll()
            state.activeReaders += readers.count
            return (nil, readers)
        }
        next.writer?.resume()
        for reader in next.readers { reader.resume() }
    }

    /// Test-Hook: kein Produktivpfad entscheidet anhand dieses Zustands.
    func currentState() -> State {
        state.withLock {
            State(
                activeReaders: $0.activeReaders,
                writerIsActive: $0.writerIsActive,
                waitingReaders: $0.waitingReaders.count,
                waitingWriters: $0.waitingWriters.count
            )
        }
    }
}
