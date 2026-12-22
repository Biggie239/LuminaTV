import Foundation
import Testing
import IPTVModels
@testable import IPTVSync
@testable import IPTVDownloads

/// Gemeinsame Aufbauten für die Fortschritts-Frist-Suiten (B-735 PR 2).
///
/// Zwei Testdateien — `DownloadProgressStallWatchTests` (Lebenszyklus: Schärfen, Zuschnitt,
/// Nachschärfen, Räumen, Token-Guard, Lesefehler) und `DownloadProgressStallRequeueTests`
/// (Ausgang und Budget) — teilen sich denselben Ausgangspunkt. Er steht hier statt verdoppelt in
/// beiden Dateien, damit eine künftige Änderung an der Verkabelung nicht zweimal nachgezogen
/// werden muss.

/// Das Bündel, das jeder Fall dieser Suiten braucht — als Typ statt als Tupel, damit vier
/// zusammengehörige Werte nicht als geratene Positionsliste durch die Tests wandern.
struct ProgressStallFixture {
    let harness: DownloadHarness
    let task: Task<Void, Never>
    let row: DownloadSnapshot
    let attemptID: UUID
}

/// Bringt eine mobilfunk-freigegebene Zeile bis zur geschärften Fortschritts-Frist: gestartet,
/// erste Meldung verbucht. Der gemeinsame Ausgangspunkt der meisten Fälle dieser Suiten — jede
/// Vervielfältigung dieser Schritte wäre genau das Rauschen, das eine Testdatei unlesbar macht,
/// ohne dass ein einziger Test dadurch mehr beweist.
func armedProgressStallHarness(
    on networkClass: DownloadNetworkClass = .expensive, byteCount: Int64 = 1_000
) async throws -> ProgressStallFixture {
    let harness = try DownloadHarness()
    let task = Task { await harness.coordinator.run() }
    let (row, attemptID) = try await harness.startCellularDownload(on: networkClass)
    harness.transport.emit(
        .progressed(attemptID: attemptID, byteCount: byteCount, expectedByteCount: nil)
    )
    await waitUntil("Erster Fortschritt ist verbucht") {
        (try? await harness.snapshot(row.id))?.byteCount == byteCount
    }
    return ProgressStallFixture(harness: harness, task: task, row: row, attemptID: attemptID)
}

/// Führt eine Zeile bis zum ersten Requeue durch die Fortschritts-Frist und lässt sie auf dem
/// teuren Pfad erneut anlaufen — der gemeinsame Ausgangspunkt der Budget-Tests.
func requeuedProgressStallHarness() async throws -> ProgressStallFixture {
    let first = try await armedProgressStallHarness()
    await first.harness.deadlines.fire()
    await waitUntil("Zeile ist zurückgestellt") {
        (try? await first.harness.snapshot(first.row.id))?.status == .queued
    }

    var attemptID2: UUID?
    await waitUntil("Zeile startet erneut auf dem teuren Pfad") {
        guard let snapshot = try? await first.harness.snapshot(first.row.id),
              snapshot.status == .downloading, snapshot.currentAttemptID != first.attemptID
        else { return false }
        attemptID2 = snapshot.currentAttemptID
        return true
    }
    let secondAttempt = try #require(attemptID2)
    first.harness.transport.emit(
        .progressed(attemptID: secondAttempt, byteCount: 1_000, expectedByteCount: nil)
    )
    await waitUntil("Zweiter Fortschritt ist verbucht") {
        (try? await first.harness.snapshot(first.row.id))?.byteCount == 1_000
    }
    return ProgressStallFixture(
        harness: first.harness, task: first.task, row: first.row, attemptID: secondAttempt
    )
}

/// Dieselbe Verkabelung wie der Harness, plus die fehlbare Lesenaht — ohne sie gäbe es den
/// vorübergehend unlesbaren Bestand im Test nicht.
func progressStallLookupCoordinator(
    for harness: DownloadHarness,
    lookup: DownloadActivationRestartOperationsFake
) -> DownloadCoordinator {
    DownloadCoordinator(
        registry: harness.registry,
        fileStore: harness.fileStore,
        transport: harness.transport,
        resolver: harness.resolver,
        sources: harness.sources,
        deadlines: harness.deadlines,
        redirects: harness.redirects,
        synthesizer: harness.synthesizer,
        appPhase: { harness.appPhase.current() },
        networkClass: harness.networkSource.query,
        now: harness.clock.now,
        removalRequest: { id in try await harness.registry.requestRemoval(id: id) },
        activationAttemptLookup: { attemptID in
            try await lookup.lookup(attemptID: attemptID)
        },
        progressSink: harness.progress
    )
}
