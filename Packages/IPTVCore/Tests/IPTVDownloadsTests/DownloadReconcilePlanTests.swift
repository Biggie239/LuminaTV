import Foundation
import Testing
import SwiftData
import IPTVModels
@testable import IPTVSync
@testable import IPTVDownloads

/// Der Startabgleich als reine Rechnung (B-624 PR 2) — ohne Dateisystem, ohne Registry.
///
/// `DownloadSnapshot` entsteht bewusst aus frei stehenden, nie gespeicherten Modellwerten;
/// Dateisystem oder Registry braucht keiner der Tests hier.
@Suite struct DownloadReconcilePlanTests {

    private func snapshot(status: DownloadStatus, attemptID: UUID?, byteCount: Int64 = 0) -> DownloadSnapshot {
        let download = OfflineDownload(
            streamID: "movie-1", sourceID: UUID(), kind: .vod, displayTitle: "Film"
        )
        let attempt = DownloadAttempt(
            downloadID: download.id,
            attemptID: attemptID ?? UUID(),
            status: DownloadAttemptStatus(rawValue: status.rawValue) ?? .failed
        )
        attempt.byteCount = byteCount
        attempt.download = download
        download.attempts = [attempt]
        download.currentAttemptID = attempt.attemptID
        return DownloadSnapshot(download, currentAttempt: attempt, attempts: [attempt])
    }

    // MARK: - Der tragende Vertrag: die Zwischenablage schlägt den lebenden Auftrag

    @Test func stagedBeatsAliveTaskInQueuedPreparingAndDownloading() {
        let attempt = UUID()
        let probe = DownloadReconcileProbe(stagedFileExists: true, taskIsAlive: true)
        for status: DownloadStatus in [.queued, .preparing, .downloading] {
            let row = snapshot(status: status, attemptID: attempt)
            let step = DownloadReconcilePlan.step(for: row, probe: probe)
            // Auch wenn zusätzlich ein Auftrag lebt: Die Datei ist der Beweis, dass er fertig
            // wurde — ein zusätzlich gemeldeter Auftrag wäre bestenfalls ein Nachzügler.
            #expect(step.event == .fileStaged(attemptID: attempt, containerExtension: nil))
            #expect(step.runsFinishPipeline)
        }
    }

    // MARK: - queued mit Abgleichskennung

    @Test func queuedWithAReconcileAttemptAdoptsALiveTask() {
        let attempt = UUID()
        let row = snapshot(status: .queued, attemptID: attempt)
        let step = DownloadReconcilePlan.step(
            for: row, probe: DownloadReconcileProbe(taskIsAlive: true)
        )
        #expect(step.event == .reconciledTaskAlive(attemptID: attempt))
        #expect(step.runsFinishPipeline == false)
    }

    @Test func queuedWithAReconcileAttemptAndNoNewEvidenceStaysUntouched() {
        let row = snapshot(status: .queued, attemptID: UUID())
        #expect(DownloadReconcilePlan.step(for: row, probe: DownloadReconcileProbe()) == .none)
    }

    // MARK: - preparing

    @Test func preparingAdoptsALiveTask() {
        let attempt = UUID()
        let row = snapshot(status: .preparing, attemptID: attempt)
        let step = DownloadReconcilePlan.step(
            for: row, probe: DownloadReconcileProbe(stagedFileExists: false, taskIsAlive: true)
        )
        #expect(step.event == .reconciledTaskAlive(attemptID: attempt))
        #expect(step.runsFinishPipeline == false)
    }

    @Test func preparingWithoutAnythingRequeues() {
        let attempt = UUID()
        let row = snapshot(status: .preparing, attemptID: attempt)
        let step = DownloadReconcilePlan.step(for: row, probe: DownloadReconcileProbe())
        #expect(step.event == .reconciledTaskMissing(attemptID: attempt))
        #expect(step.runsFinishPipeline == false)
    }

    // MARK: - downloading

    @Test func downloadingWithoutAnythingFailsInterrupted() {
        // Der Plan selbst liefert hier nur das Ereignis; dass daraus über die Übergangstabelle
        // `failed(.transferInterrupted)` wird (nie ein stiller Neuversuch), prüft die Tabelle
        // selbst — dieser Test bleibt bewusst auf der Plan-Ebene.
        let attempt = UUID()
        let row = snapshot(status: .downloading, attemptID: attempt)
        let step = DownloadReconcilePlan.step(for: row, probe: DownloadReconcileProbe())
        #expect(step.event == .reconciledTaskMissing(attemptID: attempt))
        #expect(step.runsFinishPipeline == false)

        // Die Gegenprobe: Lebt der Auftrag, gibt es gar kein Ereignis — der Transfer läuft weiter.
        let alive = DownloadReconcilePlan.step(
            for: row, probe: DownloadReconcileProbe(taskIsAlive: true)
        )
        #expect(alive == .none)
    }

    // MARK: - finishing

    @Test func finishingWithOnlyTheStoredFileCompletes() {
        // Das Absturzfenster mitten im Verschieben: Die Zwischenablage ist schon weg, die Enddatei
        // schon da, ihr Vermerk noch nicht. Kein Ereignis — die Ablage liefert die Größe nach.
        let attempt = UUID()
        let row = snapshot(status: .finishing, attemptID: attempt)
        let step = DownloadReconcilePlan.step(
            for: row, probe: DownloadReconcileProbe(storedByteCount: 100)
        )
        #expect(step.event == nil)
        #expect(step.runsFinishPipeline)
    }

    @Test func finishingWithNothingFails() {
        let attempt = UUID()
        let row = snapshot(status: .finishing, attemptID: attempt)
        let step = DownloadReconcilePlan.step(for: row, probe: DownloadReconcileProbe())
        #expect(step.event == .reconciledStagedFileMissing(attemptID: attempt))
        #expect(step.runsFinishPipeline == false)
    }

    // MARK: - completed

    @Test func completedWithWrongSizeIsTreatedAsMissing() {
        // Der Backup-Fall: Die Zeile überlebt eine Wiederherstellung, ihre Filmdatei nicht.
        let row = snapshot(status: .completed, attemptID: nil, byteCount: 100)

        let wrongSize = DownloadReconcilePlan.step(
            for: row, probe: DownloadReconcileProbe(storedByteCount: 50)
        )
        #expect(wrongSize.event == .reconciledStoredFileMissing)
        #expect(wrongSize.runsFinishPipeline == false)

        let missingEntirely = DownloadReconcilePlan.step(
            for: row, probe: DownloadReconcileProbe(storedByteCount: 0)
        )
        #expect(missingEntirely.event == .reconciledStoredFileMissing)

        // Gegenprobe: Passt die Größe, ist alles in Ordnung.
        let matching = DownloadReconcilePlan.step(
            for: row, probe: DownloadReconcileProbe(storedByteCount: 100)
        )
        #expect(matching == .none)
    }

    // MARK: - Zustände ohne Versuchskennung

    @Test func terminalStatesProduceNoEvents() {
        for status: DownloadStatus in [.failed, .cancelled] {
            let row = snapshot(status: status, attemptID: nil)
            for probe in [
                DownloadReconcileProbe(),
                DownloadReconcileProbe(stagedFileExists: true, taskIsAlive: true, storedByteCount: 100)
            ] {
                #expect(DownloadReconcilePlan.step(for: row, probe: probe) == .none)
            }
        }
    }

    // MARK: - Erschöpfend über Zustand × Sondenkombination

    /// Die Abgleich-Matrix beim Start (B-624) unabhängig nacherzählt — **bewusst nicht** dieselbe
    /// Implementierung wie `DownloadReconcilePlan.step`, sonst prüfte der Test nur sich selbst.
    /// Deckt `preparing` und `downloading` ab: Beide Zustände tragen einen Systemauftrag, und die
    /// Zwischenablage schlägt ihn in beiden — nur das Verhalten OHNE jede Spur unterscheidet sich
    /// (`downloading` meldet dann sofort den Abbruch, `preparing` fragt zuerst den Auftrag).
    private func expectedStepForPreparingOrDownloading(
        status: DownloadStatus, attempt: UUID, probe: DownloadReconcileProbe
    ) -> DownloadReconcileStep {
        if probe.stagedFileExists {
            return DownloadReconcileStep(
                event: .fileStaged(attemptID: attempt, containerExtension: nil), runsFinishPipeline: true
            )
        }
        if status == .downloading {
            if probe.taskIsAlive { return .none }
            return DownloadReconcileStep(
                event: .reconciledTaskMissing(attemptID: attempt), runsFinishPipeline: false
            )
        }
        if probe.taskIsAlive {
            return DownloadReconcileStep(
                event: .reconciledTaskAlive(attemptID: attempt), runsFinishPipeline: false
            )
        }
        return DownloadReconcileStep(
            event: .reconciledTaskMissing(attemptID: attempt), runsFinishPipeline: false
        )
    }

    /// Deckt `finishing` ab: Zwischenablage schlägt Endablage, und nur die Enddatei ohne jede Spur
    /// scheitert sichtbar statt still nachzuliefern.
    private func expectedStepForFinishing(attempt: UUID, probe: DownloadReconcileProbe) -> DownloadReconcileStep {
        if probe.stagedFileExists {
            return DownloadReconcileStep(
                event: .reconciledStagedFilePresent(attemptID: attempt), runsFinishPipeline: true
            )
        }
        if probe.storedByteCount > 0 {
            return DownloadReconcileStep(event: nil, runsFinishPipeline: true)
        }
        return DownloadReconcileStep(
            event: .reconciledStagedFileMissing(attemptID: attempt), runsFinishPipeline: false
        )
    }

    /// Deckt `interrupted` ab: Die Zeile wartet auf den ausstehenden Beweis. Liegt die
    /// Zwischenablage inzwischen doch, ist er erbracht — sonst bleibt alles, wie es ist. Der
    /// Auftrag spielt hier keine Rolle mehr: Er war beim vorigen Abgleich schon fort.
    private func expectedStepForInterrupted(
        attempt: UUID, probe: DownloadReconcileProbe
    ) -> DownloadReconcileStep {
        guard probe.stagedFileExists else { return .none }
        return DownloadReconcileStep(
            event: .fileStaged(attemptID: attempt, containerExtension: nil), runsFinishPipeline: true
        )
    }

    private func expectedStepForPreempting(
        attempt: UUID, probe: DownloadReconcileProbe
    ) -> DownloadReconcileStep {
        if probe.stagedFileExists {
            return DownloadReconcileStep(
                event: .fileStaged(attemptID: attempt, containerExtension: nil), runsFinishPipeline: true
            )
        }
        if probe.taskIsAlive {
            return DownloadReconcileStep(event: nil, runsFinishPipeline: false, cancelsTask: true)
        }
        return DownloadReconcileStep(
            event: .reconciledTaskMissing(attemptID: attempt), runsFinishPipeline: false
        )
    }

    /// Deckt `completed` sowie `failed`/`cancelled` ab: Nur `completed` prüft die Endablage.
    private func expectedStepForCompletedOrTerminal(
        status: DownloadStatus, expectedSize: Int64, probe: DownloadReconcileProbe
    ) -> DownloadReconcileStep {
        guard status == .completed else { return .none }
        if probe.storedByteCount > 0, probe.storedByteCount == expectedSize { return .none }
        return DownloadReconcileStep(event: .reconciledStoredFileMissing, runsFinishPipeline: false)
    }

    /// Deckt die vorübergehend versuchsgebundene Warteschlange ab: Datei schlägt Auftrag, ein
    /// lebender Auftrag wird adoptiert, und ohne neue Evidenz bleibt die Kennung bis zu ihrer
    /// atomaren Archivierung beim nächsten Claim stehen.
    private func expectedStepForQueued(
        attempt: UUID, probe: DownloadReconcileProbe
    ) -> DownloadReconcileStep {
        if probe.stagedFileExists {
            return DownloadReconcileStep(
                event: .fileStaged(attemptID: attempt, containerExtension: nil),
                runsFinishPipeline: true
            )
        }
        if probe.taskIsAlive {
            return DownloadReconcileStep(
                event: .reconciledTaskAlive(attemptID: attempt), runsFinishPipeline: false
            )
        }
        return .none
    }

    private func expectedStep(
        for status: DownloadStatus, attempt: UUID, expectedSize: Int64, probe: DownloadReconcileProbe
    ) -> DownloadReconcileStep {
        switch status {
        case .queued:
            return expectedStepForQueued(attempt: attempt, probe: probe)
        case .failed, .cancelled, .completed, .removing:
            return expectedStepForCompletedOrTerminal(status: status, expectedSize: expectedSize, probe: probe)
        case .preparing, .downloading:
            return expectedStepForPreparingOrDownloading(status: status, attempt: attempt, probe: probe)
        case .interrupted:
            return expectedStepForInterrupted(attempt: attempt, probe: probe)
        case .suspended:
            // Wartend ist der Normalfall (B-859): Gefunden wird nur Datei oder lebender Auftrag,
            // genau wie bei `queued` mit gehaltener Kennung — nie ein `reconciledTaskMissing`.
            return expectedStepForQueued(attempt: attempt, probe: probe)
        case .preempting:
            return expectedStepForPreempting(attempt: attempt, probe: probe)
        case .cancelling:
            return expectedStepForPreempting(attempt: attempt, probe: probe)
        case .finishing:
            return expectedStepForFinishing(attempt: attempt, probe: probe)
        }
    }

    /// Die realistische Kennungsform je Zustand für diese Matrix.
    private func realisticAttemptID(for status: DownloadStatus, attempt: UUID) -> UUID? {
        switch status {
        // `queued` und `interrupted` gehören hierher, obwohl kein Auftrag laufen muss: Genau das
        // Halten der Kennung als Ziel später Evidenz ist ihr Zweck.
        case .queued, .preparing, .downloading, .interrupted, .preempting, .suspended, .cancelling,
             .removing, .finishing:
            attempt
        case .completed, .failed, .cancelled: nil
        }
    }

    @Test func everyStateAndProbeCombinationMatchesTheDocumentedMatrix() {
        let attempt = UUID()
        let matchingSize: Int64 = 100
        let probes: [DownloadReconcileProbe] = [false, true].flatMap { staged in
            [false, true].flatMap { alive in
                [Int64(0), matchingSize].map { stored in
                    DownloadReconcileProbe(stagedFileExists: staged, taskIsAlive: alive, storedByteCount: stored)
                }
            }
        }
        // 2 (Zwischenablage) × 2 (Auftrag lebt) × 2 (Endablage leer/passend).
        #expect(probes.count == 8)

        for status in DownloadStatus.allCases {
            let row = snapshot(
                status: status, attemptID: realisticAttemptID(for: status, attempt: attempt),
                byteCount: matchingSize
            )
            for probe in probes {
                let actual = DownloadReconcilePlan.step(for: row, probe: probe)
                let expected = expectedStep(for: status, attempt: attempt, expectedSize: matchingSize, probe: probe)
                #expect(actual == expected, "Zustand \(status), Sonde \(probe)")
            }
        }
    }
}
