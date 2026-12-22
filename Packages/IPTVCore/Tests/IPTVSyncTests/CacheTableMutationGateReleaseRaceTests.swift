import Testing
import Foundation
import Synchronization
@testable import IPTVSync

/// B-908 P7-3a-1: Gibt der letzte Halter genau zwischen der fehlgeschlagenen Sofortprüfung und dem
/// Einreihen frei, kommt der Wartende ohne weitere Freigabe durch (Prüfen und Einreihen laufen unter einem Mutex).
@Suite struct CacheTableMutationGateReleaseRaceTests {
    /// Der Halter, den die Prüfnaht frei gibt (die Naht entsteht vor dem Tor, der Halter danach).
    private final class Holder: Sendable {
        private let release = Mutex<(@Sendable () -> Void)?>(nil)
        func set(_ block: @escaping @Sendable () -> Void) { release.withLock { $0 = block } }
        func fire() { release.withLock { block in block?(); block = nil } }
    }

    /// Läuft `work` innerhalb der Zeitgrenze zu Ende?
    private func finishes(within seconds: Double, _ work: @escaping @Sendable () async throws -> Void) async -> Bool {
        await withTaskGroup(of: Bool.self) { group in
            group.addTask { (try? await work()) != nil }
            group.addTask {
                try? await Task.sleep(for: .seconds(seconds))
                return false
            }
            let first = await group.next() ?? false
            group.cancelAll()
            return first
        }
    }

    @Test func einLeserDerNachDerSofortpruefungDenSchreiberFreigibtKommtDurch() async throws {
        let holder = Holder()
        let gate = CacheTableMutationGate(beforeEnqueue: { holder.fire() })
        try await gate.acquireExclusive()
        holder.set { gate.releaseExclusive() }
        let ok = await finishes(within: 2) {
            try await gate.acquireShared()
            gate.releaseShared()
        }
        #expect(ok, "der Wartende hängt nicht bis zu einer weiteren Freigabe")
        #expect(gate.currentState().activeReaders == 0 && !gate.currentState().writerIsActive)
    }

    @Test func einSchreiberDerNachDerSofortpruefungDenLeserFreigibtKommtDurch() async throws {
        let holder = Holder()
        let gate = CacheTableMutationGate(beforeEnqueue: { holder.fire() })
        try await gate.acquireShared()
        holder.set { gate.releaseShared() }
        let ok = await finishes(within: 2) {
            try await gate.acquireExclusive()
            gate.releaseExclusive()
        }
        #expect(ok)
        #expect(gate.currentState().activeReaders == 0 && !gate.currentState().writerIsActive)
    }

    @Test func einLeserBleibtHinterEinemWartendenSchreiberAuchWennDerHalterFreigibt() async throws {
        // Vorrang unverändert: Ist ein Schreiber eingereiht, gibt es für neue Leser keinen sofortigen Platz.
        let gate = CacheTableMutationGate()
        try await gate.acquireShared()
        let writer = Task { try await gate.acquireExclusive() }
        for _ in 0..<200 where gate.currentState().waitingWriters == 0 { await Task.yield(); try await Task.sleep(for: .milliseconds(5)) }
        #expect(gate.currentState().waitingWriters == 1)
        let reader = Task { try await gate.acquireShared() }
        for _ in 0..<200 where gate.currentState().waitingReaders == 0 { await Task.yield(); try await Task.sleep(for: .milliseconds(5)) }
        #expect(gate.currentState().waitingReaders == 1, "der Leser reiht sich hinter den Schreiber")
        gate.releaseShared()
        try await writer.value
        #expect(gate.currentState().writerIsActive && gate.currentState().waitingReaders == 1)
        gate.releaseExclusive()
        try await reader.value
        gate.releaseShared()
    }

    /// Abbruch genau an der sofortigen Vergabe: kein Arbeitsblock, die Belegung ist leer, der nächste Erwerb kommt durch.
    @Test func einAbbruchAnDerSofortigenVergabeLaesstKeinenBlockLaufenUndDieBelegungLeer() async throws {
        for exclusive in [false, true] {
            let holder = Holder()
            let gate = CacheTableMutationGate(beforeEnqueue: {
                holder.fire()
                withUnsafeCurrentTask { $0?.cancel() }
            })
            if exclusive { try await gate.acquireShared() } else { try await gate.acquireExclusive() }
            holder.set { if exclusive { gate.releaseShared() } else { gate.releaseExclusive() } }
            let ran = Mutex(false)
            let waiter = Task {
                if exclusive {
                    try await CacheTableMutationGate.withExclusiveAccess(on: gate) { ran.withLock { $0 = true } }
                } else {
                    try await CacheTableMutationGate.withSharedAccess(on: gate) { ran.withLock { $0 = true } }
                }
            }
            await #expect(throws: CancellationError.self) { try await waiter.value }
            #expect(!ran.withLock { $0 }, "kein Arbeitsblock nach dem Abbruch (exklusiv: \(exclusive))")
            let state = gate.currentState()
            #expect(state.activeReaders == 0 && !state.writerIsActive && state.waitingReaders == 0 && state.waitingWriters == 0)
            let next = await finishes(within: 2) {
                try await CacheTableMutationGate.withExclusiveAccess(on: gate) { }
            }
            #expect(next, "ein folgender exklusiver Erwerb kommt durch")
        }
    }
}
