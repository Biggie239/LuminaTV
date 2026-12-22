import Foundation
import Testing
import IPTVModels
@testable import IPTVSync
@testable import IPTVDownloads

/// Der Coordinator konsumiert Ereignisse nur in `run()` — jeder Test startet ihn deshalb als
/// eigene Task, emittiert über `transport.emit(...)` und wartet Effekte mit `waitUntil` ab.
/// Am Ende steht immer `transport.finish()` plus `task.cancel()`.
@Suite struct DownloadCoordinatorEventTests {

    private struct AttemptNotStarted: Error {}

    /// Bringt eine frisch angelegte Zeile bis in `downloading` und liefert sie samt
    /// Versuchskennung — der gemeinsame Vorlauf fast aller Tests hier.
    private func startDownloading(
        _ harness: DownloadHarness, streamID: String = "movie-1", allowsCellular: Bool = false
    ) async throws -> (row: DownloadSnapshot, attempt: UUID) {
        let row = try await harness.enqueue(streamID: streamID, allowsCellular: allowsCellular)
        // B-681: Der Anstoß kommt ausdrücklich über `schedulePass()` und nicht als Nebenwirkung
        // einer Pfadmeldung. `harness.enqueue` schreibt direkt in die Registry — produktiv ruft der
        // Start-Intent den Durchlauf selbst. Beim ZWEITEN Aufruf dieses Helfers wäre die Netzklasse
        // unverändert, und eine unveränderte Meldung löst seit B-681 zu Recht nichts mehr aus.
        await harness.coordinator.networkClassChanged(.unrestricted)
        await harness.coordinator.schedulePass()
        var attemptID: UUID?
        await waitUntil("Download für \(streamID) startet") {
            guard let snapshot = try? await harness.snapshot(row.id),
                  snapshot.status == .downloading else { return false }
            attemptID = snapshot.currentAttemptID
            return true
        }
        guard let attempt = attemptID else { throw AttemptNotStarted() }
        return (row, attempt)
    }

    // MARK: - Die eine Tür

    @Test func everyTransportEventGoesThroughTheOneDoor() async throws {
        let harness = try DownloadHarness()
        let task = Task { await harness.coordinator.run() }
        defer { harness.transport.finish(); task.cancel() }

        let (first, firstAttempt) = try await startDownloading(harness, streamID: "movie-1")

        // 1) `.progressed` geht durch die Tür und schreibt den Fortschritt an die Zeile.
        harness.transport.emit(
            .progressed(attemptID: firstAttempt, byteCount: 2_000_000, expectedByteCount: nil)
        )
        await waitUntil("Fortschritt gespeichert") {
            (try? await harness.snapshot(first.id))?.byteCount == 2_000_000
        }

        // 2) `.transferFailed` geht durch dieselbe Tür und beendet die Zeile sichtbar.
        harness.transport.emit(.transferFailed(attemptID: firstAttempt, reason: .timedOut))
        await waitUntil("Fehlschlag vermerkt") {
            (try? await harness.snapshot(first.id))?.status == .failed
        }
        let failed = try #require(try await harness.snapshot(first.id))
        #expect(failed.failureReason == .timedOut)

        // 3) `.fileStaged` geht ebenso durch die Tür — an einer zweiten Zeile, weil die erste
        // keinen Versuch mehr trägt.
        let (second, secondAttempt) = try await startDownloading(harness, streamID: "movie-2")
        try harness.stage(secondAttempt)
        harness.transport.emit(.fileStaged(attemptID: secondAttempt, containerExtension: "mp4"))
        await waitUntil("Zweite Zeile abgeschlossen") {
            (try? await harness.snapshot(second.id))?.status == .completed
        }
    }

    @Test func fileStagedRunsPromotionAndCompletesTheRow() async throws {
        let harness = try DownloadHarness()
        let task = Task { await harness.coordinator.run() }
        defer { harness.transport.finish(); task.cancel() }

        let (row, attempt) = try await startDownloading(harness)
        try harness.stage(attempt, byteCount: 4_000)
        harness.transport.emit(.fileStaged(attemptID: attempt, containerExtension: "mp4"))

        await waitUntil("Zeile ist fertig") {
            (try? await harness.snapshot(row.id))?.status == .completed
        }
        let completed = try #require(try await harness.snapshot(row.id))
        let expectedName = DownloadFileName(attemptID: attempt, containerExtension: "mp4").value
        #expect(completed.relativeFilePath == expectedName)
        #expect(completed.byteCount == 4_000)
        // Die Datei liegt jetzt in der Endablage, nicht mehr in der Zwischenablage.
        #expect(harness.fileStore.stagedFileExists(attemptID: attempt) == false)
        #expect(harness.fileStore.storedFileExists(relativeFilePath: expectedName))
    }

    @Test func promotionFailureBecomesStoreFailedAndSettlesBothFiles() async throws {
        let harness = try DownloadHarness(fileStore: {
            FailingFileStore(base: $0, promoteFailure: .storageUnavailable)
        })
        let task = Task { await harness.coordinator.run() }
        defer { harness.transport.finish(); task.cancel() }

        let (row, attempt) = try await startDownloading(harness)
        try harness.stage(attempt)
        harness.transport.emit(.fileStaged(attemptID: attempt, containerExtension: "mp4"))

        await waitUntil("Ablage scheitert sichtbar") {
            (try? await harness.snapshot(row.id))?.status == .failed
        }
        let failed = try #require(try await harness.snapshot(row.id))
        #expect(failed.failureReason == .storageUnavailable)
        #expect(failed.relativeFilePath == nil)
        // Beide Dateien sind weg: Die Zwischenablage wurde geräumt, die Endablage existiert
        // mangels erfolgreichem Verschieben ohnehin nie.
        #expect(harness.fileStore.stagedFileExists(attemptID: attempt) == false)
        let name = DownloadFileName(attemptID: attempt, containerExtension: "mp4").value
        #expect(harness.fileStore.storedFileExists(relativeFilePath: name) == false)
    }

    @Test func aLateStagedFileOfACancelledAttemptIsDeletedImmediately() async throws {
        let harness = try DownloadHarness()
        let task = Task { await harness.coordinator.run() }
        defer { harness.transport.finish(); task.cancel() }

        let (row, attempt) = try await startDownloading(harness)
        let outcome = await harness.coordinator.cancel(id: row.id)
        #expect(outcome == .done)

        // Der Transport hat die Datei synchron übernommen, bevor die Meldung ankommt — genau
        // der Fall, den der Vertrag von `fileStaged` beschreibt.
        try harness.stage(attempt)
        harness.transport.emit(.fileStaged(attemptID: attempt, containerExtension: "mp4"))

        await waitUntil("Die herrenlose Datei wird geräumt") {
            harness.fileStore.stagedFileExists(attemptID: attempt) == false
        }
        let cancelled = try #require(try await harness.snapshot(row.id))
        #expect(cancelled.status == .cancelled)
        #expect(cancelled.relativeFilePath == nil)
    }

    @Test func aLateStagedFileOfTheCompletedLoserIsDeletedImmediately() async throws {
        let harness = try DownloadHarness()
        let row = try await harness.enqueue(streamID: "movie-completed-race")
        let winner = UUID()
        _ = try await harness.registry.apply(.claimed(attemptID: winner), to: row.id)
        _ = try await harness.registry.apply(
            .reconciledTaskMissing(attemptID: winner), to: row.id
        )
        let loser = try #require(
            try await harness.registry.claimNextRunnable(networkClass: .unrestricted)
                .claimedRow?.currentAttemptID
        )
        _ = try await harness.registry.apply(
            .taskStarted(attemptID: loser, expectedByteCount: 4_000), to: row.id
        )
        _ = try await harness.registry.apply(
            .fileStaged(attemptID: winner, containerExtension: "mp4"), to: row.id
        )
        // **Die fertige Zeile braucht ihre Datei wirklich** (B-847). Der Startabgleich von `run()` prüft
        // jede `completed`-Zeile gegen die Platte und setzt eine Zeile ohne Datei auf `failed/fileMissing`
        // — das ist richtig so, siehe `DownloadReconcilePlan.completedStep`. Der frühere Aufbau buchte
        // `.stored`, ohne je eine Datei abzulegen; ob der Abgleich die Zeile vor oder nach der
        // Momentaufnahme des Tests verdarb, entschied die Reihenfolge der Tasks (12 von 200 rot).
        try harness.stage(winner)
        let name = DownloadFileName(attemptID: winner, containerExtension: "mp4").value
        let size = try harness.fileStore.promote(attemptID: winner, to: name, expectedByteCount: nil)
        _ = try await harness.registry.apply(
            .stored(attemptID: winner, byteCount: size), to: row.id
        )

        let task = Task { await harness.coordinator.run() }
        defer { harness.transport.finish(); task.cancel() }
        try harness.stage(loser)
        harness.transport.emit(.fileStaged(attemptID: loser, containerExtension: "mp4"))

        await waitUntil("Die spaete Verliererdatei wird geraeumt") {
            harness.fileStore.stagedFileExists(attemptID: loser) == false
        }
        let completed = try #require(try await harness.snapshot(row.id))
        #expect(completed.status == .completed)
        #expect(completed.currentAttemptID == winner)
        #expect(completed.retainedAttemptIDs.isEmpty)
    }

    @Test func aStagedFileWithoutAnyRowIsDeletedImmediately() async throws {
        let harness = try DownloadHarness()
        let task = Task { await harness.coordinator.run() }
        defer { harness.transport.finish(); task.cancel() }

        let orphanAttempt = UUID()
        try harness.stage(orphanAttempt)
        harness.transport.emit(.fileStaged(attemptID: orphanAttempt, containerExtension: "mp4"))

        await waitUntil("Die Datei ohne Zeile wird geräumt") {
            harness.fileStore.stagedFileExists(attemptID: orphanAttempt) == false
        }
        #expect(try await harness.registry.all().isEmpty)
    }

    @Test func theMarkerIsAcknowledgedOnlyAfterEverythingBeforeIt() async throws {
        let harness = try DownloadHarness()
        let task = Task { await harness.coordinator.run() }
        defer { harness.transport.finish(); task.cancel() }

        let (_, firstAttempt) = try await startDownloading(harness, streamID: "movie-1")
        let second = try await harness.enqueue(streamID: "movie-2")

        try harness.stage(firstAttempt)
        harness.transport.emit(.fileStaged(attemptID: firstAttempt, containerExtension: "mp4"))
        harness.transport.emit(.backgroundEventsFinished(pool: .wifiOnly))

        await waitUntil("Die Quittung trifft ein") {
            await harness.transport.calls.contains(.acknowledge(.wifiOnly))
        }

        let calls = await harness.transport.calls
        let acknowledgeIndex = try #require(calls.firstIndex(of: .acknowledge(.wifiOnly)))
        let beginIndices = calls.indices.filter {
            if case .begin = calls[$0] { return true }
            return false
        }
        // Zwei `begin`: der ursprüngliche Start und der Folgestart der zweiten Zeile — beide
        // liegen vor der Quittung, weil die Zuteilung noch innerhalb der `fileStaged`-Behandlung
        // läuft, bevor die Schleife den Marker überhaupt liest.
        #expect(beginIndices.count == 2)
        #expect(beginIndices.allSatisfy { $0 < acknowledgeIndex })
        let secondRow = try #require(try await harness.snapshot(second.id))
        #expect(secondRow.status == .downloading)
    }

    @Test func progressBelowTheDeltaDoesNotTouchTheRegistry() async throws {
        let harness = try DownloadHarness()
        let task = Task { await harness.coordinator.run() }
        defer { harness.transport.finish(); task.cancel() }

        let (row, attempt) = try await startDownloading(harness)
        let delta = DownloadPolicy.progressWriteDelta
        let baseline: Int64 = 2_000_000

        harness.transport.emit(.progressed(attemptID: attempt, byteCount: baseline, expectedByteCount: nil))
        await waitUntil("Basiswert gespeichert") {
            (try? await harness.snapshot(row.id))?.byteCount == baseline
        }

        // Unterhalb des Deltas: Wird dieser Wert fälschlich gespeichert, würde der DRITTE Wert
        // (unten) NICHT mehr auslösen, weil er dann von einem verschobenen Basiswert aus
        // gerechnet würde. Der Endwert unten ist damit der Beweis, nicht nur eine Momentaufnahme.
        harness.transport.emit(
            .progressed(attemptID: attempt, byteCount: baseline + delta - 1, expectedByteCount: nil)
        )
        harness.transport.emit(
            .progressed(attemptID: attempt, byteCount: baseline + delta, expectedByteCount: nil)
        )

        await waitUntil("Dritter Fortschritt löst aus, weil er vom echten Basiswert aus gerechnet wird") {
            (try? await harness.snapshot(row.id))?.byteCount == baseline + delta
        }
    }

    @Test func cancelPersistsTheWithdrawalBeforeCancellingTheTask() async throws {
        let harness = try DownloadHarness()
        let task = Task { await harness.coordinator.run() }
        defer { harness.transport.finish(); task.cancel() }

        let (row, attempt) = try await startDownloading(harness)
        let outcome = await harness.coordinator.cancel(id: row.id)

        #expect(outcome == .done)
        await waitUntil("Der angeforderte Abbruch ist terminal verarbeitet") {
            (try? await harness.snapshot(row.id))?.status == .cancelled
        }
        let cancelled = try #require(try await harness.snapshot(row.id))
        #expect(cancelled.status == .cancelled)
        #expect(cancelled.currentAttemptID != nil)
        #expect(await harness.transport.cancelledAttempts == [attempt])

        // Ein verspätetes Ereignis über den zurückgezogenen Versuch findet die Persistenz schon
        // vor und verpufft — bewiesen über den Marker, damit wirklich abgewartet wird, statt eine
        // bereits zutreffende Bedingung sofort zu bestätigen.
        harness.transport.emit(.transferFailed(attemptID: attempt, reason: .transferFailed))
        harness.transport.emit(.backgroundEventsFinished(pool: .wifiOnly))
        await waitUntil("Alles Vorherige ist verarbeitet") {
            await harness.transport.calls.contains(.acknowledge(.wifiOnly))
        }
        let stillCancelled = try #require(try await harness.snapshot(row.id))
        #expect(stillCancelled.status == .cancelled)
        #expect(stillCancelled.failureReason == nil)
    }

    @Test func cancelOnACompletedRowIsRejectedWithoutRemovingIt() async throws {
        let harness = try DownloadHarness()
        let task = Task { await harness.coordinator.run() }
        defer { harness.transport.finish(); task.cancel() }

        let (row, attempt) = try await startDownloading(harness)
        try harness.stage(attempt)
        harness.transport.emit(.fileStaged(attemptID: attempt, containerExtension: "mp4"))
        await waitUntil("Zeile abgeschlossen") {
            (try? await harness.snapshot(row.id))?.status == .completed
        }
        let path = try #require(try await harness.snapshot(row.id)?.relativeFilePath)

        let outcome = await harness.coordinator.cancel(id: row.id)

        #expect(outcome == .notApplicable)
        #expect(try await harness.registry.download(id: row.id)?.status == .completed)
        #expect(harness.fileStore.storedFileExists(relativeFilePath: path))
    }

    // MARK: - Nützlich

    @Test func acknowledgeWithoutHeldHandlerIsANoOp() async throws {
        let harness = try DownloadHarness()
        let task = Task { await harness.coordinator.run() }
        defer { harness.transport.finish(); task.cancel() }

        harness.transport.emit(.backgroundEventsFinished(pool: .wifiOnly))
        await waitUntil("Die Quittung kommt trotzdem an") {
            await harness.transport.calls.contains(.acknowledge(.wifiOnly))
        }
        // Ohne jede Zeile ist das ohne Wirkung — kein Absturz, keine Registry-Änderung.
        #expect(try await harness.registry.all().isEmpty)
    }

    @Test func extensionFallbackUsesTheRowWhenTheEventCarriesNone() async throws {
        let harness = try DownloadHarness()
        let task = Task { await harness.coordinator.run() }
        defer { harness.transport.finish(); task.cancel() }

        let (row, attempt) = try await startDownloading(harness)
        try harness.stage(attempt)
        // Kein Antwortkontext — wie beim Startabgleich nach einem Absturz. Die Endung muss aus
        // dem Katalogwert der Zeile kommen, den `enqueue` mit "mp4" gesetzt hat.
        harness.transport.emit(.fileStaged(attemptID: attempt, containerExtension: nil))

        await waitUntil("Zeile abgeschlossen") {
            (try? await harness.snapshot(row.id))?.status == .completed
        }
        let completed = try #require(try await harness.snapshot(row.id))
        let expectedName = DownloadFileName(attemptID: attempt, containerExtension: "mp4").value
        #expect(completed.relativeFilePath == expectedName)
    }
}
