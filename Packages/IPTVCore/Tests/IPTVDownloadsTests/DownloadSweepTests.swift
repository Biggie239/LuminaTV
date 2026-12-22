import Foundation
import Testing
import IPTVModels
@testable import IPTVSync
@testable import IPTVDownloads

/// Der Kehraus des Startabgleichs (`DownloadCoordinator.reconcile()`) gegen ein ECHTES
/// Temp-Dateisystem (B-624-Neuentwurf, PR 2): Waisen-Dateien ohne tragende Zeile verschwinden,
/// gepufferte Duplikate am Ergebnis nichts mehr ändern, und eine Zeile, deren Datei ein Backup
/// nicht überlebt hat, heilt sichtbar zu `failed`.
@Suite struct DownloadSweepTests {

    // MARK: - Kleine Bausteine

    /// Eine Zeile samt des Versuchs, den sie trägt, und ihres Standes VOR dem Abgleich — der
    /// Beleg für „unangetastet" ist die Gleichheit gegen genau diesen Schnappschuss.
    private struct AttemptRow {
        let id: UUID
        let attempt: UUID
        let before: DownloadSnapshot
    }

    private func name(_ attemptID: UUID) -> String {
        DownloadFileName(attemptID: attemptID, containerExtension: "mp4").value
    }

    private func status(_ id: UUID, in harness: DownloadHarness) async -> DownloadStatus? {
        (try? await harness.snapshot(id))?.status
    }

    private func claim(_ id: UUID, attempt: UUID, in harness: DownloadHarness) async throws {
        try await harness.registry.apply(.claimed(attemptID: attempt), to: id)
    }

    private func start(_ id: UUID, attempt: UUID, in harness: DownloadHarness) async throws {
        try await harness.registry.apply(
            .taskStarted(attemptID: attempt, expectedByteCount: nil), to: id
        )
    }

    private func markStaged(_ id: UUID, attempt: UUID, in harness: DownloadHarness) async throws {
        try await harness.registry.apply(
            .fileStaged(attemptID: attempt, containerExtension: "mp4"), to: id
        )
    }

    /// Bringt eine frische Zeile bis `preparing` (nur `claimed`).
    private func preparingRow(_ streamID: String, in harness: DownloadHarness) async throws -> AttemptRow {
        let row = try await harness.enqueue(streamID: streamID)
        let attempt = UUID()
        try await claim(row.id, attempt: attempt, in: harness)
        let before = try #require(try await harness.snapshot(row.id))
        return AttemptRow(id: row.id, attempt: attempt, before: before)
    }

    /// Bringt eine frische Zeile bis `downloading` (`claimed` + `taskStarted`).
    private func downloadingRow(_ streamID: String, in harness: DownloadHarness) async throws -> AttemptRow {
        let prepared = try await preparingRow(streamID, in: harness)
        try await start(prepared.id, attempt: prepared.attempt, in: harness)
        let before = try #require(try await harness.snapshot(prepared.id))
        return AttemptRow(id: prepared.id, attempt: prepared.attempt, before: before)
    }

    /// Bringt eine frische Zeile bis `finishing` (zusätzlich `fileStaged`) — ohne jede physische
    /// Datei. Ob und welche Datei physisch daneben liegt, entscheidet der Aufrufer.
    private func finishingRow(_ streamID: String, in harness: DownloadHarness) async throws -> AttemptRow {
        let downloading = try await downloadingRow(streamID, in: harness)
        try await markStaged(downloading.id, attempt: downloading.attempt, in: harness)
        let before = try #require(try await harness.snapshot(downloading.id))
        return AttemptRow(id: downloading.id, attempt: downloading.attempt, before: before)
    }

    /// Bringt eine frische Zeile bis `completed`: staged, verschoben, vermerkt — über den echten
    /// `DownloadFileStore` und die echte `.stored`-Quittung, nicht über einen Kurzschluss.
    private func completedRow(
        _ streamID: String, byteCount: Int, in harness: DownloadHarness
    ) async throws -> AttemptRow {
        let base = try await finishingRow(streamID, in: harness)
        try harness.stage(base.attempt, byteCount: byteCount)
        let size = try harness.fileStore.promote(
            attemptID: base.attempt, to: name(base.attempt), expectedByteCount: nil
        )
        try await harness.registry.apply(.stored(attemptID: base.attempt, byteCount: size), to: base.id)
        let before = try #require(try await harness.snapshot(base.id))
        return AttemptRow(id: base.id, attempt: base.attempt, before: before)
    }

    // MARK: - Der Kehraus

    /// Drei Zeilen in verschiedenen Zuständen plus Waisen-Dateien: Der Kehraus behält genau die
    /// Vereinigung der Schonlisten — nur die Waisen verschwinden.
    @Test func theSweepKeepsExactlyTheUnionOfTheSnapshots() async throws {
        let harness = try DownloadHarness()
        // Wartend, ohne Versuch: darf keine Datei behalten.
        _ = try await harness.enqueue(streamID: "sweep-queued")

        // Läuft mit fertiger Zwischenablage — der Abgleich fördert sie bis `completed`; die dabei
        // entstehende Enddatei muss die Schonliste erreichen.
        let running = try await downloadingRow("sweep-downloading", in: harness)
        try harness.stage(running.attempt, byteCount: 2_000)

        // Schon fertig: ihre Enddatei ist die zweite legitime Datei im Kehraus.
        let done = try await completedRow("sweep-completed", byteCount: 3_000, in: harness)

        // Die Waisen: keine Zeile trägt sie.
        let orphanStaged = UUID()
        try harness.stage(orphanStaged, byteCount: 500)
        let orphanStoredAttempt = UUID()
        try harness.stage(orphanStoredAttempt, byteCount: 700)
        _ = try harness.fileStore.promote(
            attemptID: orphanStoredAttempt, to: name(orphanStoredAttempt), expectedByteCount: nil
        )

        let runTask = Task { await harness.coordinator.run() }
        await waitUntil("die laufende Zeile ist fertig abgelegt") {
            await status(running.id, in: harness) == .completed
        }
        // Der Kehraus läuft im Abgleich bewusst NACH den Übergängen — ihre Obligationen sind die
        // Regel-Löschungen, er nur das Sicherheitsnetz. Auf `completed` zu warten reicht deshalb
        // nicht; gewartet wird auf den Kehraus selbst.
        await waitUntil("der Kehraus hat beide Waisen entfernt") {
            !harness.fileStore.stagedFileExists(attemptID: orphanStaged)
                && !harness.fileStore.storedFileExists(relativeFilePath: name(orphanStoredAttempt))
        }

        // Und er hat dabei nichts Legitimes mitgenommen — das ist die eigentliche Gefahr.
        #expect(harness.fileStore.storedFileExists(relativeFilePath: name(running.attempt)))
        #expect(harness.fileStore.storedFileExists(relativeFilePath: name(done.attempt)))

        harness.transport.finish()
        await runTask.value
    }

    // MARK: - Gepufferte Duplikate

    /// Ein spätes, gepuffertes Duplikat — der Transport hatte dieselbe Datei längst gemeldet,
    /// bevor der Prozess neu startete und der Abgleich sie unabhängig entdeckte. Es darf am
    /// bereits fertigen Ergebnis nichts mehr ändern.
    @Test func bufferedDuplicateEventsAfterReconcileDoNoHarm() async throws {
        let harness = try DownloadHarness()
        let row = try await downloadingRow("buffered-duplicate", in: harness)
        try harness.stage(row.attempt, byteCount: 3_000)

        // Gepuffert, bevor `run()` zu konsumieren beginnt: derselbe `fileStaged`, den der
        // Abgleich selbst gleich über die Zwischenablage entdeckt, plus der Quittungsmarker.
        harness.transport.emit(.fileStaged(attemptID: row.attempt, containerExtension: "mp4"))
        harness.transport.emit(.backgroundEventsFinished(pool: .wifiOnly))

        let runTask = Task { await harness.coordinator.run() }
        await waitUntil("der Marker wurde quittiert") {
            await harness.transport.calls.contains(.acknowledge(.wifiOnly))
        }

        let finalRow = try await harness.snapshot(row.id)
        #expect(finalRow?.status == .completed)
        #expect(finalRow?.currentAttemptID != nil)
        #expect(harness.fileStore.storedFileExists(relativeFilePath: name(row.attempt)))
        #expect(harness.fileStore.storedByteCount(relativeFilePath: name(row.attempt)) == 3_000)
        #expect(harness.fileStore.stagedFileExists(attemptID: row.attempt) == false)

        harness.transport.finish()
        await runTask.value
    }

    // MARK: - Der Backup-Nachweis

    /// Der lokale Store überlebt eine Wiederherstellung, die Filmdatei nicht (`Files` ist vom
    /// Backup ausgeschlossen, die Registry-Zeile in Application Support nicht). Eine vollständige
    /// Zeile ohne ihre Datei heilt sichtbar zu `failed`, nie still zu „Verfügbar offline".
    @Test func aRestoredRowWithoutItsFileHealsToFailedOnReconcile() async throws {
        let harness = try DownloadHarness()
        let row = try await completedRow("restored-without-file", byteCount: 5_000, in: harness)
        try harness.fileStore.removeStoredFile(relativeFilePath: name(row.attempt))

        let runTask = Task { await harness.coordinator.run() }
        await waitUntil("die wiederhergestellte Zeile scheitert sichtbar") {
            await status(row.id, in: harness) == .failed
        }

        let healed = try await harness.snapshot(row.id)
        #expect(healed?.status == .failed)
        #expect(healed?.failureReason == .fileMissing)
        #expect(healed?.relativeFilePath == nil)
        #expect(healed?.currentAttemptID != nil)

        harness.transport.finish()
        await runTask.value
    }
}
