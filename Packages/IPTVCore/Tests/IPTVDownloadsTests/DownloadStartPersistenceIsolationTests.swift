import Testing
import IPTVModels
@testable import IPTVSync
@testable import IPTVDownloads

/// Ein fremder Persistenzfehler darf die Aufräumpflicht des gerade erzeugten Systemauftrags
/// nicht verändern. Das actor-weite Stoppsignal und das lokale Schreibergebnis sind zwei
/// verschiedene Wahrheiten, sobald der Coordinator an einem anderen Actor wartet.
@Suite struct DownloadStartPersistenceIsolationTests {

    @Test func aForeignPersistenceFailureDoesNotSuppressStartCleanup() async throws {
        let harness = try DownloadHarness()
        let run = Task { await harness.coordinator.run() }
        defer { harness.transport.finish(); run.cancel() }

        let row = try await harness.enqueue()
        let creationGate = TestSignal()
        await harness.transport.setBeginCreationGate(creationGate)

        async let starting: Void = harness.coordinator.networkClassChanged(.unrestricted)
        await waitUntil("Der Transport hat den Abbruch geprüft, aber noch keinen Auftrag erzeugt") {
            await harness.transport.isWaitingBeforeTaskCreation
        }
        let attemptID = try #require(try await harness.snapshot(row.id)?.currentAttemptID)

        // Der erste Abbruch findet noch keinen Systemauftrag. Danach entsteht er trotzdem, weil
        // der Transport seine Abbruchprüfung bereits passiert hatte.
        #expect(await harness.coordinator.cancel(id: row.id) == .done)
        // Ein unabhängiges Terminalereignis kann während derselben Actor-Suspendierung den
        // globalen Stoppmarker setzen. Es darf nicht darüber entscheiden, ob DIESER Start seinen
        // abgewiesenen Vermerk aufräumt.
        await harness.coordinator.markTerminalEventUnprocessed()
        await creationGate.open()
        _ = await starting

        await waitUntil("Der nachträglich erzeugte Auftrag wird mit einem zweiten Abbruch beendet") {
            (try? await harness.snapshot(row.id))?.status == .cancelled
        }
        let cancellations = await harness.transport.cancelledAttempts.filter { $0 == attemptID }
        #expect(cancellations.count == 2)
        #expect(try await harness.snapshot(row.id)?.status == .cancelled)
        try await harness.expectNoStalledOccupiedRows()
    }
}
