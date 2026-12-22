import Foundation
import Testing
import SwiftData
import IPTVModels
@testable import IPTVSync
@testable import IPTVDownloads

/// Welche Datei wem gehört (B-624-Neuentwurf).
///
/// Die Artefakt-Deklaration eines Zustands ist die einzige Wahrheit darüber, was auf der Platte
/// liegen darf: Sowohl die Löschaufträge der Übergänge als auch die Schonliste des Kehrauses leiten
/// sich allein aus ihr ab. Diese Suite prüft beide Ableitungen — und die Absturzfenster, an denen
/// sich zeigt, ob sie tragen.
@Suite struct DownloadArtifactTests {

    private func makeQueued(_ registry: DownloadRegistry) async throws -> DownloadSnapshot {
        try await registry.enqueue(
            streamID: "movie-1", sourceID: UUID(), kind: .vod, displayTitle: "Film"
        )
    }

    /// Der Zielname ist nicht mehr frei wählbar — er wird aus dem Versuch abgeleitet.
    private func fileName(_ attemptID: UUID) -> DownloadFileName {
        DownloadFileName(attemptID: attemptID, containerExtension: "mp4")
    }

    private func makeSnapshot(
        status: DownloadAttemptStatus, attemptID: UUID = UUID(), path: String?
    ) -> DownloadSnapshot {
        let download = OfflineDownload(
            streamID: "movie-1", sourceID: UUID(), kind: .vod, displayTitle: "Film"
        )
        let attempt = DownloadAttempt(
            downloadID: download.id, attemptID: attemptID, status: status
        )
        attempt.relativeFilePath = path
        attempt.download = download
        download.attempts = [attempt]
        download.currentAttemptID = attemptID
        return DownloadSnapshot(download, currentAttempt: attempt, attempts: [attempt])
    }

    // MARK: - Löschaufträge

    @Test func aFailedFinishOwesBothFilesAndCanNameThem() async throws {
        let registry = DownloadRegistry(modelContainer: try makeDownloadContainer())
        let queued = try await makeQueued(registry)
        let attempt = UUID()
        _ = try await registry.apply(.claimed(attemptID: attempt), to: queued.id)
        _ = try await registry.apply(.taskStarted(attemptID: attempt, expectedByteCount: 100), to: queued.id)
        _ = try await registry.apply(
            .fileStaged(attemptID: attempt, containerExtension: "mp4"), to: queued.id
        )

        let failed = try await registry.apply(
            .storeFailed(attemptID: attempt, reason: .storageUnavailable), to: queued.id
        )

        // Beim Scheitern der Endablage können BEIDE Dateien herumliegen — und erst seit der
        // Zielname vor dem Verschieben an der Zeile steht, ist die zweite überhaupt löschbar.
        #expect(failed.storedFilePathsToRemove == [fileName(attempt).value])
        // Beide konkreten Aufträge müssen VOR der Mutation entstehen — danach könnte der
        // Aufrufer die Dateien nicht mehr finden.
        #expect(failed.stagedAttemptIDsToRemove == [attempt])
        #expect(failed.stagedFilesToPromote.isEmpty)
    }

    @Test func losingCompletionOwesTheStoredFileWithItsPath() async throws {
        let registry = DownloadRegistry(modelContainer: try makeDownloadContainer())
        let queued = try await makeQueued(registry)
        let attempt = UUID()
        _ = try await registry.apply(.claimed(attemptID: attempt), to: queued.id)
        _ = try await registry.apply(.taskStarted(attemptID: attempt, expectedByteCount: 100), to: queued.id)
        _ = try await registry.apply(
            .fileStaged(attemptID: attempt, containerExtension: "mp4"), to: queued.id
        )
        _ = try await registry.apply(.stored(attemptID: attempt, byteCount: 100), to: queued.id)

        let missing = try await registry.apply(.reconciledStoredFileMissing, to: queued.id)

        #expect(missing.storedFilePathsToRemove == [fileName(attempt).value])
        // Nur die Endablage fällt an; eine Zwischenablage gibt es nach dem Verschieben nicht mehr.
        #expect(missing.stagedAttemptIDsToRemove.isEmpty)
        let stored = try #require(await registry.download(id: queued.id))
        // Der Pfad fällt mit seiner Berechtigung: Die Zeile behauptet keine Datei mehr.
        #expect(stored.relativeFilePath == nil)
        #expect(stored.failureReason == .fileMissing)
    }

    // MARK: - Vom Löschauftrag zur gelöschten Datei

    @Test("Der Löschauftrag einer herrenlosen Datei entfernt sie wirklich von der Platte")
    func settlingAnOrphanRemovalOrderRemovesTheStagedFile() async throws {
        // **Die Suite prüfte bisher nur die Ankündigung.** Zwischen ihr und der Platte liegt aber
        // `settle`, und das liest ausschließlich `stagedAttemptIDsToRemove`. Ohne diesen Test
        // könnte die Ankündigung stimmen und trotzdem nichts geschehen.
        let harness = try DownloadHarness()
        let attempt = UUID()
        try harness.stage(attempt)
        #expect(harness.fileStore.stagedFileExists(attemptID: attempt))

        let orphan = try await harness.registry.apply(
            .fileStaged(attemptID: attempt, containerExtension: "mp4"), to: UUID()
        )
        await harness.coordinator.settle(orphan)

        #expect(!harness.fileStore.stagedFileExists(attemptID: attempt))
    }

    @Test("Der Löschauftrag eines Ersatzes lässt die Datei des Altversuchs liegen")
    func settlingAReplacementKeepsTheRetainedStagedFile() async throws {
        // Die Gegenprobe zur selben Naht — und die teurere Richtung: Hier steht ein vollständiger
        // Film auf der Platte, den erst eine spätere Meldung abholt.
        let harness = try DownloadHarness()
        let queued = try await harness.enqueue()
        let oldAttempt = UUID()
        _ = try await harness.registry.apply(.claimed(attemptID: oldAttempt), to: queued.id)
        _ = try await harness.registry.apply(
            .reconciledTaskMissing(attemptID: oldAttempt), to: queued.id
        )
        try harness.stage(oldAttempt)

        let replacement = try await harness.registry.apply(
            .claimed(attemptID: UUID()), to: queued.id
        )
        await harness.coordinator.settle(replacement)

        #expect(harness.fileStore.stagedFileExists(attemptID: oldAttempt))
    }

    // MARK: - Die Absturzfenster um die Endablage

    @Test func theDestinationIsRecordedBeforeTheMoveSoACrashCannotOrphanIt() async throws {
        // Stirbt der Prozess zwischen dem Verschieben und dem Vermerk, stand die Zeile früher auf
        // `finishing` OHNE Zielnamen: Der Abgleich hielt den Transfer für abgerissen, und der
        // Kehraus löschte die fertige Datei — ein vollständiger Film für nichts.
        let registry = DownloadRegistry(modelContainer: try makeDownloadContainer())
        let queued = try await makeQueued(registry)
        let attempt = UUID()
        _ = try await registry.apply(.claimed(attemptID: attempt), to: queued.id)
        _ = try await registry.apply(.taskStarted(attemptID: attempt, expectedByteCount: 100), to: queued.id)

        let staged = try await registry.apply(
            .fileStaged(attemptID: attempt, containerExtension: "mp4"), to: queued.id
        )

        let row = try #require(staged.snapshot)
        #expect(row.status == .finishing)
        // Beide Namen stehen fest, also verschont der Kehraus beide Dateien.
        #expect(row.keptStagedAttemptIDs == [attempt])
        #expect(row.keptStoredFileName == fileName(attempt).value)

        // Der Abgleich stößt die Endablage erneut an; der Name überlebt das.
        let resumed = try await registry.apply(
            .reconciledStagedFilePresent(attemptID: attempt), to: queued.id
        )
        #expect(resumed.snapshot?.relativeFilePath == fileName(attempt).value)

        let completed = try await registry.apply(.stored(attemptID: attempt, byteCount: 100), to: queued.id)
        #expect(completed.snapshot?.status == .completed)
        #expect(completed.snapshot?.relativeFilePath == fileName(attempt).value)
    }

    @Test func theDestinationAlwaysBelongsToTheRowsOwnAttempt() async throws {
        // Der Zielname wird an der Tür aus dem geprüften Versuch GEBILDET, nicht mitgeliefert.
        // Ein Aufrufer kann der Zeile deshalb keinen fremden Namen unterschieben — das Ereignis
        // trägt nur die Endung, und die entscheidet nichts über die Zugehörigkeit.
        let registry = DownloadRegistry(modelContainer: try makeDownloadContainer())
        let queued = try await makeQueued(registry)
        let attempt = UUID()
        _ = try await registry.apply(.claimed(attemptID: attempt), to: queued.id)
        _ = try await registry.apply(.taskStarted(attemptID: attempt, expectedByteCount: 100), to: queued.id)

        let staged = try await registry.apply(
            .fileStaged(attemptID: attempt, containerExtension: "mkv"), to: queued.id
        )

        let path = try #require(staged.snapshot?.relativeFilePath)
        #expect(DownloadFileName.belongs(path, to: attempt))
        #expect(path.hasSuffix(".mkv"))
    }

    @Test func aFinishedTransferSurvivesAMissingStartRecord() async throws {
        // Dasselbe Fenster eine Stufe früher: Der Transfer wurde fertig, bevor sein Start
        // vermerkt werden konnte. Die übernommene Datei ist der Beweis, dass er lief.
        let registry = DownloadRegistry(modelContainer: try makeDownloadContainer())
        let queued = try await makeQueued(registry)
        let attempt = UUID()
        _ = try await registry.apply(.claimed(attemptID: attempt), to: queued.id)

        let staged = try await registry.apply(
            .fileStaged(attemptID: attempt, containerExtension: "mp4"), to: queued.id
        )

        #expect(staged.accepted)
        #expect(staged.snapshot?.status == .finishing)
    }

    // MARK: - Was ein abgewiesenes Ereignis hinterlässt

    @Test func aStaleStagingReportStillOwesItsFile() async throws {
        // Die Datei liegt VOR ihrer Meldung auf der Platte. Ein Abschluss gewinnt auch gegen den
        // angeforderten Abbruch, solange derselbe Versuch noch an der Zeile hängt.
        let registry = DownloadRegistry(modelContainer: try makeDownloadContainer())
        let queued = try await makeQueued(registry)
        let attempt = UUID()
        _ = try await registry.apply(.claimed(attemptID: attempt), to: queued.id)
        _ = try await registry.apply(.taskStarted(attemptID: attempt, expectedByteCount: 100), to: queued.id)
        _ = try await registry.apply(.userRequestedCancel, to: queued.id)

        let late = try await registry.apply(
            .fileStaged(attemptID: attempt, containerExtension: "mp4"), to: queued.id
        )

        #expect(late.accepted)
        #expect(late.snapshot?.status == .finishing)
        #expect(late.stagedFilesToPromote.count == 1)
        #expect(late.stagedAttemptIDsToRemove.isEmpty)
        #expect(late.storedFilePathsToRemove.isEmpty)
    }

    @Test func aStagingReportForAVanishedRowOwesItsFile() async throws {
        let registry = DownloadRegistry(modelContainer: try makeDownloadContainer())
        let attempt = UUID()

        let orphan = try await registry.apply(
            .fileStaged(attemptID: attempt, containerExtension: "mp4"), to: UUID()
        )

        #expect(orphan.accepted == false)
        #expect(orphan.stagedAttemptIDsToRemove == [attempt])
        #expect(orphan.storedFilePathsToRemove.isEmpty)
    }

    @Test func aRejectedEventOfTheCurrentAttemptOwesNothing() async throws {
        // Die Gegenprobe, und die wichtigere Richtung: Gehört der Versuch noch der Zeile, ist ein
        // Löschauftrag ein Datenverlust. Nur veraltete Ereignisse hinterlassen Herrenloses.
        let registry = DownloadRegistry(modelContainer: try makeDownloadContainer())
        let queued = try await makeQueued(registry)
        let attempt = UUID()
        _ = try await registry.apply(.claimed(attemptID: attempt), to: queued.id)
        _ = try await registry.apply(.taskStarted(attemptID: attempt, expectedByteCount: 100), to: queued.id)

        // Im Laden ist dieses Abgleich-Ereignis nicht vorgesehen — die Zeile trägt den Versuch aber.
        let rejected = try await registry.apply(
            .reconciledStagedFilePresent(attemptID: attempt), to: queued.id
        )

        #expect(rejected.rejection == .notApplicable)
        #expect(rejected.stagedFilesToPromote.isEmpty)
        #expect(rejected.stagedAttemptIDsToRemove.isEmpty)
        #expect(rejected.storedFilePathsToRemove.isEmpty)
    }

    @Test func aStaleProgressReportOwesNothing() async throws {
        // Fortschritt behauptet keine Datei — nur was eine Datei behauptet, kann eine hinterlassen.
        let registry = DownloadRegistry(modelContainer: try makeDownloadContainer())
        let queued = try await makeQueued(registry)
        let attempt = UUID()
        _ = try await registry.apply(.claimed(attemptID: attempt), to: queued.id)
        _ = try await registry.apply(.taskStarted(attemptID: attempt, expectedByteCount: 100), to: queued.id)
        _ = try await registry.apply(.userRequestedCancel, to: queued.id)

        let late = try await registry.apply(
            .progressed(attemptID: attempt, byteCount: 50, expectedByteCount: 100), to: queued.id
        )

        #expect(late.rejection == .notApplicable)
        #expect(late.stagedFilesToPromote.isEmpty)
        #expect(late.stagedAttemptIDsToRemove.isEmpty)
        #expect(late.storedFilePathsToRemove.isEmpty)
    }

    @Test func replacingAQueuedReconcileAttemptRetainsTheOldStagingFile() async throws {
        let registry = DownloadRegistry(modelContainer: try makeDownloadContainer())
        let queued = try await makeQueued(registry)
        let oldAttempt = UUID()
        let newAttempt = UUID()
        _ = try await registry.apply(.claimed(attemptID: oldAttempt), to: queued.id)
        _ = try await registry.apply(
            .reconciledTaskMissing(attemptID: oldAttempt), to: queued.id
        )

        let replacement = try await registry.apply(
            .claimed(attemptID: newAttempt), to: queued.id
        )

        // Der alte Versuch bleibt als Alias adressierbar. Seine fertige Datei darf deshalb weder
        // als Löschauftrag noch beim nächsten Kehraus verschwinden.
        #expect(replacement.stagedFilesToPromote.isEmpty)
        #expect(replacement.storedFilePathsToRemove.isEmpty)
        // **Die wichtigere Richtung hängt direkt an der konkreten Menge:**
        // `settle` löscht ausschließlich, was hier steht. Käme die alte Kennung hinein, wäre ein
        // vollständiger Film weg — genau der Verlust, gegen den B-641 antritt.
        #expect(replacement.stagedAttemptIDsToRemove.isEmpty)
        #expect(replacement.snapshot?.currentAttemptID == newAttempt)
        #expect(replacement.snapshot?.retainedAttemptIDs == [oldAttempt])
        #expect(replacement.snapshot?.keptStagedAttemptIDs == [oldAttempt, newAttempt])
    }

    // MARK: - Woraus der Kehraus seine Schonliste bildet

    @Test func theKeepSetsFollowTheLegalArtifactsOfEachState() throws {
        // Unabhängige Erwartungstabelle: Der Kehraus darf nie selbst rechnen, sondern nur
        // vereinigen, was hier herauskommt.
        let attempt = UUID()
        let expected: [DownloadStatus: (UUID?, String?)] = [
            // B-641: Nach dem Startabgleich hält `queued` die Kennung bis zum atomaren Claim.
            .queued: (attempt, nil),
            .preparing: (attempt, nil),
            .downloading: (attempt, nil),
            // Dauerhaft ruhend mit Schonung: Die Nutzerin entscheidet über einen Neuversuch.
            .interrupted: (attempt, nil),
            .preempting: (attempt, nil),
            // B-859: Die Kennung trägt den Fortsetzungsblock, und ein Kaltstart kann noch eine fertig
            // gewordene Datei vorfinden — der Kehraus schont beides.
            .suspended: (attempt, nil),
            .cancelling: (attempt, nil),
            // Die Löschabsicht behält ihre Zwischenablage, bis das Terminalereignis sie vollzieht
            // — sonst räumte der Kehraus einem noch laufenden Auftrag die Datei unter den Füßen weg.
            .removing: (attempt, nil),
            .finishing: (attempt, "film.mp4"),
            .completed: (nil, "film.mp4"),
            .failed: (nil, nil),
            .cancelled: (nil, nil)
        ]
        for status in DownloadStatus.allCases {
            let internalStatus = DownloadAttemptStatus(rawValue: status.rawValue) ?? .failed
            let snapshot = makeSnapshot(
                status: internalStatus, attemptID: attempt, path: "film.mp4"
            )
            let want = try #require(expected[status])
            #expect(snapshot.keptStagedAttemptIDs == Set([want.0].compactMap { $0 }))
            #expect(snapshot.keptStoredFileName == want.1)
        }
    }

}
