import Foundation
import Testing
import IPTVModels
@testable import IPTVSync
@testable import IPTVDownloads

/// Der Startabgleich (`DownloadCoordinator.reconcile()`) gegen ein ECHTES Temp-Dateisystem
/// (B-624-Neuentwurf, PR 2).
///
/// Alle Ausgangszustände entstehen über die Registry-Tür (`registry.apply`) plus echte Dateien im
/// Harness-Wurzelverzeichnis — nie über einen Fake-Zustand, der die Fehlerklasse selbst verdecken
/// würde, für die diese Suite existiert (liegengebliebene Absturzfenster zwischen Registry und
/// Platte).
@Suite struct DownloadCoordinatorReconcileTests {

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

    // MARK: - Die Matrix

    /// Je eine Zeile pro Zeile der Abgleich-Matrix aus `DownloadCoordinator+Reconcile.swift`.
    private struct ReconcileMatrix {
        let preparingStaged: AttemptRow
        let preparingAlive: AttemptRow
        let preparingNothing: AttemptRow
        let downloadingStaged: AttemptRow
        let downloadingAlive: AttemptRow
        let downloadingNothing: AttemptRow
        let finishingStaged: AttemptRow
        let finishingStoredOnly: AttemptRow
        let finishingNothing: AttemptRow
        let completedIntact: AttemptRow
        let completedMissing: AttemptRow
        /// Vertritt zugleich die Gruppe „queued, failed, cancelled" der Tabelle: Alle drei
        /// Endzustände laufen im Abgleich durch denselben `case .queued, .failed, .cancelled:
        /// return .none`-Zweig — ein zweites terminales Beispiel prüfte keine zusätzliche Zeile
        /// Produktionscode.
        let queued: DownloadSnapshot
        let failed: AttemptRow
    }

    private func arrangeReconcileMatrix(in harness: DownloadHarness) async throws -> ReconcileMatrix {
        // preparing: Zwischenablage vorhanden — der Transfer war fertig, bevor sein Start
        // vermerkt werden konnte. Bewusst OHNE `fileStaged`-Ereignis: Genau das synthetisiert
        // der Abgleich selbst aus der vorgefundenen Datei.
        let preparingStaged = try await preparingRow("preparing-staged", in: harness)
        try harness.stage(preparingStaged.attempt, byteCount: 4_000)
        // preparing: Auftrag lebt — Adoption nach `downloading`.
        let preparingAlive = try await preparingRow("preparing-alive", in: harness)
        // preparing: nichts — zurück nach `queued`; der nächste Claim archiviert die Kennung.
        let preparingNothing = try await preparingRow("preparing-nothing", in: harness)

        // downloading: Zwischenablage vorhanden — dieselbe Regel wie in `preparing`.
        let downloadingStaged = try await downloadingRow("downloading-staged", in: harness)
        try harness.stage(downloadingStaged.attempt, byteCount: 6_000)
        // downloading: Auftrag lebt — kein Ereignis, der Transfer läuft weiter.
        let downloadingAlive = try await downloadingRow("downloading-alive", in: harness)
        // downloading: nichts — sichtbar `failed(transferInterrupted)`, nie ein stiller Neuversuch.
        let downloadingNothing = try await downloadingRow("downloading-nothing", in: harness)

        // finishing: Zwischenablage noch vorhanden — Absturz VOR dem Verschieben. Die Pipeline
        // verschiebt hier erst durch den Abgleich selbst (`finishStorage`).
        let finishingStaged = try await finishingRow("finishing-staged", in: harness)
        try harness.stage(finishingStaged.attempt, byteCount: 8_000)
        // finishing: Endablage schon intakt — Absturz NACH dem Verschieben, VOR dem Vermerk.
        // `promote` erkennt „schon verschoben" und liefert die Größe nach.
        let finishingStoredOnly = try await finishingRow("finishing-stored-only", in: harness)
        try harness.stage(finishingStoredOnly.attempt, byteCount: 9_000)
        _ = try harness.fileStore.promote(
            attemptID: finishingStoredOnly.attempt, to: name(finishingStoredOnly.attempt),
            expectedByteCount: nil
        )
        // finishing: nichts — `failed(transferInterrupted)`.
        let finishingNothing = try await finishingRow("finishing-nothing", in: harness)

        // completed: Datei intakt — unangetastet.
        let completedIntact = try await completedRow("completed-intact", byteCount: 1_000, in: harness)
        // completed: Datei fehlt — der Backup-Fall, sichtbar `failed(fileMissing)`.
        let completedMissing = try await completedRow("completed-missing", byteCount: 1_500, in: harness)
        try harness.fileStore.removeStoredFile(relativeFilePath: name(completedMissing.attempt))

        // queued / failed: kein Ereignis.
        let queuedRow = try await harness.enqueue(streamID: "queued-untouched")
        let queued = try #require(try await harness.snapshot(queuedRow.id))
        let failedBase = try await preparingRow("failed-untouched", in: harness)
        try await harness.registry.apply(
            .transferFailed(attemptID: failedBase.attempt, reason: .networkUnavailable),
            to: failedBase.id
        )
        let failed = AttemptRow(
            id: failedBase.id, attempt: failedBase.attempt,
            before: try #require(try await harness.snapshot(failedBase.id))
        )

        return ReconcileMatrix(
            preparingStaged: preparingStaged, preparingAlive: preparingAlive,
            preparingNothing: preparingNothing, downloadingStaged: downloadingStaged,
            downloadingAlive: downloadingAlive, downloadingNothing: downloadingNothing,
            finishingStaged: finishingStaged, finishingStoredOnly: finishingStoredOnly,
            finishingNothing: finishingNothing, completedIntact: completedIntact,
            completedMissing: completedMissing, queued: queued, failed: failed
        )
    }

    /// Prüft die `preparing`- und `downloading`-Zeilen der Matrix.
    private func assertPreparingAndDownloading(
        _ matrix: ReconcileMatrix, in harness: DownloadHarness
    ) async throws {
        #expect(try await harness.snapshot(matrix.preparingStaged.id)?.status == .completed)
        #expect(
            harness.fileStore.storedFileExists(relativeFilePath: name(matrix.preparingStaged.attempt))
        )
        #expect(harness.fileStore.stagedFileExists(attemptID: matrix.preparingStaged.attempt) == false)

        let afterPreparingAlive = try await harness.snapshot(matrix.preparingAlive.id)
        #expect(afterPreparingAlive?.status == .downloading)
        #expect(afterPreparingAlive?.currentAttemptID == matrix.preparingAlive.attempt)

        let afterPreparingNothing = try await harness.snapshot(matrix.preparingNothing.id)
        #expect(afterPreparingNothing?.status == .queued)
        #expect(afterPreparingNothing?.currentAttemptID == matrix.preparingNothing.attempt)

        #expect(try await harness.snapshot(matrix.downloadingStaged.id)?.status == .completed)
        #expect(
            harness.fileStore.storedFileExists(relativeFilePath: name(matrix.downloadingStaged.attempt))
        )

        // Der Kernbeleg für „kein Ereignis": bitgenau derselbe Schnappschuss wie vor dem Abgleich.
        #expect(try await harness.snapshot(matrix.downloadingAlive.id) == matrix.downloadingAlive.before)

        // Kein Auftrag, keine Datei — aber auch kein Beweis für ein Scheitern: Die Meldung eines
        // fertigen Transfers kann den Abgleich überholen. Die Zeile behauptet deshalb nur die
        // Unterbrechung und behält ihre Kennung als Ziel für die nachgereichte Meldung.
        let afterDownloadingNothing = try await harness.snapshot(matrix.downloadingNothing.id)
        #expect(afterDownloadingNothing?.status == .interrupted)
        #expect(afterDownloadingNothing?.failureReason == .transferInterrupted)
        #expect(afterDownloadingNothing?.currentAttemptID == matrix.downloadingNothing.attempt)
    }

    /// Prüft die `finishing`-, `completed`- und die beiden terminalen Zeilen der Matrix.
    private func assertFinishingAndCompleted(
        _ matrix: ReconcileMatrix, in harness: DownloadHarness
    ) async throws {
        #expect(try await harness.snapshot(matrix.finishingStaged.id)?.status == .completed)
        #expect(
            harness.fileStore.storedByteCount(relativeFilePath: name(matrix.finishingStaged.attempt))
                == 8_000
        )

        #expect(try await harness.snapshot(matrix.finishingStoredOnly.id)?.status == .completed)
        #expect(
            harness.fileStore
                .storedByteCount(relativeFilePath: name(matrix.finishingStoredOnly.attempt)) == 9_000
        )

        let afterFinishingNothing = try await harness.snapshot(matrix.finishingNothing.id)
        #expect(afterFinishingNothing?.status == .failed)
        #expect(afterFinishingNothing?.failureReason == .transferInterrupted)

        #expect(try await harness.snapshot(matrix.completedIntact.id) == matrix.completedIntact.before)
        #expect(
            harness.fileStore.storedFileExists(relativeFilePath: name(matrix.completedIntact.attempt))
        )

        let afterCompletedMissing = try await harness.snapshot(matrix.completedMissing.id)
        #expect(afterCompletedMissing?.status == .failed)
        #expect(afterCompletedMissing?.failureReason == .fileMissing)
        #expect(afterCompletedMissing?.relativeFilePath == nil)

        #expect(try await harness.snapshot(matrix.queued.id) == matrix.queued)
        #expect(try await harness.snapshot(matrix.failed.id) == matrix.failed.before)
    }

    @Test func reconcileConsumesEveryFailedCandidateBeforeRestoringTheActiveAttempt() async throws {
        let harness = try DownloadHarness(fileStore: {
            FailingFileStore(base: $0, promoteFailure: .storageUnavailable)
        })
        let row = try await harness.enqueue(streamID: "candidate-chain")
        let secondCandidate = UUID()
        try await claim(row.id, attempt: secondCandidate, in: harness)
        _ = try await harness.registry.apply(
            .reconciledTaskMissing(attemptID: secondCandidate), to: row.id
        )
        let firstCandidate = try #require(
            try await harness.registry.claimNextRunnable(networkClass: .unrestricted)
                .claimedRow?.currentAttemptID
        )
        _ = try await harness.registry.apply(
            .reconciledTaskMissing(attemptID: firstCandidate), to: row.id
        )
        let replacement = try #require(
            try await harness.registry.claimNextRunnable(networkClass: .unrestricted)
                .claimedRow?.currentAttemptID
        )
        try await start(row.id, attempt: replacement, in: harness)
        try await markStaged(row.id, attempt: firstCandidate, in: harness)
        try await markStaged(row.id, attempt: secondCandidate, in: harness)
        try harness.stage(firstCandidate)
        try harness.stage(secondCandidate)
        await harness.transport.setAlive([.wifiOnly: [replacement]])

        let reconciled = await harness.coordinator.reconcile()

        #expect(reconciled)
        let restored = try #require(try await harness.snapshot(row.id))
        #expect(restored.currentAttemptID == replacement)
        #expect(restored.status == .downloading)
        #expect(restored.retainedAttemptIDs.isEmpty)
        #expect(harness.fileStore.stagedFileExists(attemptID: firstCandidate) == false)
        #expect(harness.fileStore.stagedFileExists(attemptID: secondCandidate) == false)
    }

    /// Je ein Szenario pro Matrixzeile aus `DownloadCoordinator+Reconcile.swift`, alle in einem
    /// einzigen `reconcile()`-Durchlauf gegen echte Dateien geheilt.
    @Test func reconcileHealsEveryCrashWindowEndToEnd() async throws {
        let harness = try DownloadHarness()
        let matrix = try await arrangeReconcileMatrix(in: harness)
        await harness.transport.setAlive([
            .wifiOnly: [matrix.preparingAlive.attempt, matrix.downloadingAlive.attempt]
        ])

        let runTask = Task { await harness.coordinator.run() }
        // `reconcile()` liest die Zeilen nach `createdAt` ABSTEIGEND und verarbeitet sie streng
        // sequenziell — `preparingStaged` ist die ZUERST angelegte und damit die LETZTE Zeile
        // der Schleife. Sobald sie ihren Zielzustand zeigt, sind alle anderen zwölf bereits
        // verarbeitet; das genügt als Konvergenzsignal für den gesamten Durchlauf.
        await waitUntil("alle Absturzfenster sind abgeglichen") {
            let a = await status(matrix.preparingStaged.id, in: harness)
            let d = await status(matrix.downloadingStaged.id, in: harness)
            let g = await status(matrix.finishingStaged.id, in: harness)
            let h = await status(matrix.finishingStoredOnly.id, in: harness)
            let i = await status(matrix.finishingNothing.id, in: harness)
            let k = await status(matrix.completedMissing.id, in: harness)
            return a == .completed && d == .completed && g == .completed && h == .completed
                && i == .failed && k == .failed
        }

        try await assertPreparingAndDownloading(matrix, in: harness)
        try await assertFinishingAndCompleted(matrix, in: harness)

        harness.transport.finish()
        await runTask.value
    }

    // MARK: - Zombies

    /// Jeder lebende Systemauftrag, den keine Zeile mehr trägt, wird abgebrochen — **ohne** dass
    /// dabei irgendeine Zeile geschrieben wird.
    @Test func zombieTasksAreCancelledWithoutAnyRegistryWrite() async throws {
        let harness = try DownloadHarness()
        let controlOne = try await harness.enqueue(streamID: "zombie-control-one")
        let controlTwo = try await harness.enqueue(streamID: "zombie-control-two")
        let beforeOne = try await harness.snapshot(controlOne.id)
        let beforeTwo = try await harness.snapshot(controlTwo.id)

        // Ein lebender Systemauftrag, den KEINE Zeile trägt — etwa aus einer verworfenen
        // Installation oder einem längst ersetzten Versuch.
        let zombie = UUID()
        await harness.transport.setAlive([.wifiOnly: [zombie]])

        let runTask = Task { await harness.coordinator.run() }
        await waitUntil("der Zombie wurde abgebrochen") {
            await harness.transport.cancelledAttempts.contains(zombie)
        }

        #expect(await harness.transport.cancelledAttempts == [zombie])
        // Der Beleg für „kein Registry-Schreibvorgang": Beide unbeteiligten Zeilen sind
        // bit-identisch zu vorher — jeder Übergang hätte mindestens ein Feld verändert — und die
        // Registry trägt weiterhin exakt zwei Zeilen, keine dritte ist entstanden oder verschwunden.
        #expect(try await harness.snapshot(controlOne.id) == beforeOne)
        #expect(try await harness.snapshot(controlTwo.id) == beforeTwo)
        #expect(try await harness.registry.all().count == 2)

        harness.transport.finish()
        await runTask.value
    }
}
