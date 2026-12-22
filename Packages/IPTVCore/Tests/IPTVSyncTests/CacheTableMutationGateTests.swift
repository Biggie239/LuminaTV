import Testing
@testable import IPTVSync

/// B-634: Der Legacy-Scan arbeitet mit `fetchOffset`; daher dürfen Schreibvorgänge die Tabellen
/// nicht zwischen zwei Seiten verschieben. Das Tor ist ein Leser-/Schreiber-Tor: Importe teilen
/// sich die normale Sperre, nur der kurze Waisen-Scan schließt sie vorübergehend aus.
@Suite struct CacheTableMutationGateTests {
    @Test func sharedMutationWaitsForExclusiveCacheScan() async throws {
        let gate = CacheTableMutationGate()
        let scanMayFinish = TestSignal()
        let scanHasEntered = TestSignal()

        let scan = Task {
            try await CacheTableMutationGate.withExclusiveAccess(on: gate) {
                await scanHasEntered.open()
                await scanMayFinish.wait()
            }
        }
        await scanHasEntered.wait()

        let mutationEntered = TestSignal()
        let mutation = Task {
            try await CacheTableMutationGate.withSharedAccess(on: gate) {
                await mutationEntered.open()
            }
        }
        await waitUntil("der Import wartet auf den Cache-Scan") {
            gate.currentState().waitingReaders == 1
        }
        #expect(gate.currentState().activeReaders == 0)

        await scanMayFinish.open()
        try await scan.value
        await mutationEntered.wait()
        try await mutation.value
    }

    @Test func cancelledReaderLeavesTheQueueWithoutRunning() async throws {
        let gate = CacheTableMutationGate()
        let scanMayFinish = TestSignal()
        let scanHasEntered = TestSignal()
        let mutationEntered = TestSignal()

        let scan = Task {
            try await CacheTableMutationGate.withExclusiveAccess(on: gate) {
                await scanHasEntered.open()
                await scanMayFinish.wait()
            }
        }
        await scanHasEntered.wait()

        let cancelledMutation = Task {
            try await CacheTableMutationGate.withSharedAccess(on: gate) {
                await mutationEntered.open()
            }
        }
        await waitUntil("der abgebrochene Import steht in der Warteschlange") {
            gate.currentState().waitingReaders == 1
        }
        cancelledMutation.cancel()
        do {
            try await cancelledMutation.value
            Issue.record("ein abgebrochener Wartender darf die Mutation nicht ausführen")
        } catch is CancellationError {}

        #expect(gate.currentState().waitingReaders == 0)
        await scanMayFinish.open()
        try await scan.value
        #expect(gate.currentState().activeReaders == 0)
    }
}
