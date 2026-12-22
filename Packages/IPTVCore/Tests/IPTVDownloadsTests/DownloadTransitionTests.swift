import Foundation
import Testing
import IPTVModels
@testable import IPTVSync
@testable import IPTVDownloads

/// Die Übergangstabelle ist die Spezifikation des gesamten Download-Lebenszyklus (B-624-Neuentwurf).
/// Sie wird deshalb erschöpfend geprüft — jedes Paar aus Zustand und Ereignis, nicht nur die
/// interessanten. Genau das fehlte im Vorgängerentwurf: Dort war jede Regel eine eigene Methode,
/// und zwei davon wurden nie erreicht.
@Suite struct DownloadTransitionTests {
    private let attempt = UUID()

    /// Alle Ereignisse, die eine Beobachtung über einen konkreten Versuch tragen.
    private func boundEvents(of attemptID: UUID) -> [DownloadEvent] {
        [
            .preempted(attemptID: attemptID),
            .preemptionRequested(attemptID: attemptID),
            .preemptionWithdrawn(attemptID: attemptID),
            .firstByteDeadlineExpired(attemptID: attemptID, confirmsStall: true),
            .taskStarted(attemptID: attemptID, expectedByteCount: 100),
            .progressed(attemptID: attemptID, byteCount: 10, expectedByteCount: 100),
            .fileStaged(attemptID: attemptID, containerExtension: "mp4"),
            .transferFailed(attemptID: attemptID, reason: .transferFailed),
            .taskCancelled(attemptID: attemptID),
            .stored(attemptID: attemptID, byteCount: 100),
            .storeFailed(attemptID: attemptID, reason: .storageUnavailable),
            .reconciledTaskAlive(attemptID: attemptID),
            .reconciledTaskMissing(attemptID: attemptID),
            .reconciledStagedFilePresent(attemptID: attemptID),
            .reconciledStagedFileMissing(attemptID: attemptID),
            // Beide fehlten hier und rutschten damit an der erschöpfenden Matrix vorbei — genau
            // die Lücke, durch die viermal dieselbe Fehlerklasse auftrat (B-719).
            .cellularStallConfirmed(attemptID: attemptID),
            .networkClassChangedMidTransfer(attemptID: attemptID),
            .startWillUseSynthesizedAddress(attemptID: attemptID),
            // B-859: Die fünf Ereignisse der Zurückstellung sind alle an ihren Versuch gebunden.
            .suspensionRequested(attemptID: attemptID, reason: .accessContended),
            .taskSuspended(attemptID: attemptID, resumable: true),
            .transferContended(attemptID: attemptID, resumable: true),
            .resumeClaimed(attemptID: attemptID),
            .resumeRejected(attemptID: attemptID)
        ]
    }

    /// Alle Ereignisse, die keinen Versuch beobachten.
    private var unboundEvents: [DownloadEvent] {
        [
            .userRequestedCancel, .userRequestedRemove, .userRequestedRetry,
            .claimed(attemptID: attempt), .sourceUnavailable, .reconciledStoredFileMissing,
            .cellularStallSuperseded, .failureSupersededByNetworkChange
        ]
    }

    private func outcome(
        _ status: DownloadStatus, _ event: DownloadEvent, attempt: UUID? = nil
    ) -> DownloadTransitionResult {
        DownloadTransition.outcome(from: status, currentAttemptID: attempt, event: event)
    }

    private func accepted(
        _ status: DownloadStatus, _ event: DownloadEvent, attempt: UUID? = nil
    ) -> DownloadTransitionOutcome? {
        guard case let .accepted(value) = outcome(status, event, attempt: attempt) else { return nil }
        return value
    }

    // MARK: - Das Vokabular

    @Test func everyEventIsEitherBoundOrUnbound() {
        // Die Weißliste der ungebundenen Ereignisse. Jedes neue Ereignis zwingt der Compiler im
        // `attemptID`-Switch zu einer Einordnung, und diese Zahl zwingt sie hier zu einer
        // BEWUSSTEN: Eine stillschweigend ungebundene Neuerung fällt auf, statt durchzurutschen.
        // `userRequestedRemove` fehlte hier bisher — die Zahl stimmte, die Abdeckung nicht: Die
        // erschöpfende Matrix unten hat dieses Ereignis nie geprüft. Jetzt vollzählig.
        #expect(boundEvents(of: attempt).count + unboundEvents.count == 31)

        for event in boundEvents(of: attempt) {
            #expect(event.attemptID == attempt)
        }
        for event in unboundEvents {
            #expect(event.attemptID == nil)
        }
    }

    // MARK: - Versuchsbindung

    @Test func everyBoundEventOfAnOtherAttemptIsRejectedInEveryState() {
        // DIE Kernzusage: Eine Beobachtung über einen abgebrochenen oder ersetzten Versuch findet
        // an der Tür niemanden mehr — unabhängig vom Zustand der Zeile und unabhängig davon,
        // welche Art von Beobachtung es war.
        let stale = UUID()
        for status in DownloadStatus.allCases {
            for event in boundEvents(of: stale) {
                #expect(outcome(status, event, attempt: attempt) == .rejected(.staleAttempt))
            }
        }
    }

    @Test func aRowWithoutAnAttemptRejectsEveryBoundEvent() {
        for status in DownloadStatus.allCases {
            for event in boundEvents(of: attempt) {
                #expect(outcome(status, event) == .rejected(.staleAttempt))
            }
        }
    }

    @Test func anEventWithoutAnAttemptIsNotBlockedByOne() {
        // Nutzer-Absichten meinen die Zeile als Ganzes und dürfen nie an der Versuchsprüfung
        // scheitern — sonst wäre ein Abbruch während eines laufenden Versuchs unmöglich.
        #expect(accepted(.downloading, .userRequestedCancel, attempt: attempt)?.nextStatus == .cancelling)
    }

    // MARK: - Der glückliche Weg

    @Test func theHappyPathMintsKeepsAndClearsTheAttempt() {
        let claim = accepted(.queued, .claimed(attemptID: attempt))
        #expect(claim?.nextStatus == .preparing)
        #expect(claim?.attemptAction == .archiveAndMint(attempt))

        let started = accepted(.preparing, .taskStarted(attemptID: attempt, expectedByteCount: 900),
                               attempt: attempt)
        #expect(started?.nextStatus == .downloading)
        #expect(started?.attemptAction == .keep)

        let staged = accepted(.downloading, .fileStaged(attemptID: attempt, containerExtension: "mp4"), attempt: attempt)
        #expect(staged?.nextStatus == .finishing)

        let stored = accepted(.finishing, .stored(attemptID: attempt, byteCount: 900), attempt: attempt)
        #expect(stored?.nextStatus == .completed)
        #expect(stored?.attemptAction == .clear)
    }

    @Test func leavingCompletedOwesTheStoredFile() {
        let missing = accepted(.completed, .reconciledStoredFileMissing)
        #expect(missing?.nextStatus == .failed)
        #expect(missing?.failureReason == .fileMissing)
    }

    // MARK: - Abgleich nach einem Neustart

    @Test func reconcileDistinguishesPreparingFromDownloading() {
        // Dasselbe Ereignis, zwei Bedeutungen: In der Vorbereitung war noch kein Auftrag
        // gestartet — die Zeile darf zurück in die Warteschlange. Beim Laden ist der Transfer
        // abgerissen ODER fertig geworden, ohne dass seine Meldung schon da war — und wird in
        // beiden Fällen NIE still neu gestartet.
        #expect(accepted(.preparing, .reconciledTaskMissing(attemptID: attempt),
                         attempt: attempt)?.nextStatus == .queued)
        let interrupted = accepted(.downloading, .reconciledTaskMissing(attemptID: attempt),
                                   attempt: attempt)
        #expect(interrupted?.nextStatus == .interrupted)
        #expect(interrupted?.failureReason == .transferInterrupted)
        // Der Kern des Fixes: Die Kennung bleibt, sonst fände die nachgereichte Meldung ihre
        // Zeile nicht mehr und die fertige Datei würde als herrenlos gelöscht.
        #expect(interrupted?.attemptAction == .keep)
    }

    @Test func anInterruptedRowIsCompletedByItsLateEvidence() {
        // Die Selbstheilung — und die Gegenrichtung: Eine nachgereichte Fehlermeldung beendet die
        // Zeile terminal, statt sie ewig unterbrochen stehen zu lassen.
        let healed = accepted(.interrupted, .fileStaged(attemptID: attempt, containerExtension: "mp4"),
                              attempt: attempt)
        #expect(healed?.nextStatus == .finishing)
        #expect(healed?.attemptAction == .keep)

        let resolved = accepted(.interrupted,
                                .transferFailed(attemptID: attempt, reason: .networkUnavailable),
                                attempt: attempt)
        #expect(resolved?.nextStatus == .failed)
        #expect(resolved?.failureReason == .networkUnavailable)
        #expect(resolved?.attemptAction == .clear)
        // Was `failed` nicht mehr führen darf, muss der Übergang wegräumen.
    }

    @Test func aLiveTaskIsAdoptedIntoDownloading() {
        // Der Prozess starb zwischen `resume` und dem Vermerk — der Auftrag läuft weiter.
        let adopted = accepted(.preparing, .reconciledTaskAlive(attemptID: attempt), attempt: attempt)
        #expect(adopted?.nextStatus == .downloading)
        #expect(adopted?.attemptAction == .keep)
    }

    @Test func aFinishedTransferIsAcceptedEvenWithoutItsStartHavingBeenRecorded() {
        // Das dritte Absturzfenster: Der Transfer wurde fertig, bevor sein Start vermerkt werden
        // konnte. Die übernommene Datei ist der Beweis, dass er lief — sie zu verwerfen hieße,
        // eine vollständige Übertragung wegen eines fehlenden Vermerks zu wiederholen.
        let staged = accepted(.preparing, .fileStaged(attemptID: attempt, containerExtension: "mp4"),
                              attempt: attempt)
        #expect(staged?.nextStatus == .finishing)
        // Eine gewöhnliche Warteschlangenzeile hat keinen Versuch — dort bleibt es abgewiesen.
        #expect(outcome(.queued, .fileStaged(attemptID: attempt, containerExtension: "mp4"))
            == .rejected(.staleAttempt))
    }

    @Test func finishingIsResumedIdempotently() {
        let resumed = accepted(.finishing, .reconciledStagedFilePresent(attemptID: attempt),
                               attempt: attempt)
        #expect(resumed?.nextStatus == .finishing)
        #expect(resumed?.attemptAction == .keep)
    }

    @Test func finishingWithoutAnyFileFails() {
        let lost = accepted(.finishing, .reconciledStagedFileMissing(attemptID: attempt),
                            attempt: attempt)
        #expect(lost?.nextStatus == .failed)
        #expect(lost?.failureReason == .transferInterrupted)
    }

    // MARK: - Verdrängung

    @Test func preemptionReturnsToTheQueueAndReleasesTheAttempt() {
        let preempted = accepted(.downloading, .preempted(attemptID: attempt), attempt: attempt)
        #expect(preempted?.nextStatus == .queued)
        #expect(preempted?.attemptAction == .clear)
        #expect(preempted?.failureReason == nil)
    }

    @Test func aRequestedPreemptionKeepsTheAttemptUntilItsTerminalEvent() {
        let requested = accepted(
            .downloading, .preemptionRequested(attemptID: attempt), attempt: attempt
        )
        #expect(requested?.nextStatus == .preempting)
        #expect(requested?.attemptAction == .keep)

        let completed = accepted(
            .preempting, .fileStaged(attemptID: attempt, containerExtension: "mp4"), attempt: attempt
        )
        #expect(completed?.nextStatus == .finishing)
        #expect(completed?.attemptAction == .keep)

        let cancelled = accepted(
            .preempting, .taskCancelled(attemptID: attempt), attempt: attempt
        )
        #expect(cancelled?.nextStatus == .queued)
        #expect(cancelled?.attemptAction == .clear)

        let failed = accepted(
            .preempting, .transferFailed(attemptID: attempt, reason: .transferFailed), attempt: attempt
        )
        #expect(failed?.nextStatus == .queued)
        #expect(failed?.attemptAction == .clear)
    }

    @Test func aTransferFailureCompletesAnAlreadyRequestedCancellation() {
        let failed = accepted(
            .cancelling, .transferFailed(attemptID: attempt, reason: .transferFailed), attempt: attempt
        )
        #expect(failed?.nextStatus == .cancelled)
        #expect(failed?.attemptAction == .clear)
    }

    @Test func preparationCanBePreemptedWhenItsNetworkPermissionChanges() {
        let preempted = accepted(.preparing, .preempted(attemptID: attempt), attempt: attempt)
        #expect(preempted?.nextStatus == .queued)
        #expect(preempted?.attemptAction == .clear)
    }

    @Test func onlyAClaimedOrActiveTransferCanBePreempted() {
        for status in [DownloadStatus.queued, .finishing, .completed, .failed, .cancelled] {
            #expect(outcome(status, .preempted(attemptID: attempt), attempt: attempt)
                == .rejected(.notApplicable))
        }
    }

    // Die Tabellenzeilen der Erste-Byte-Frist stehen in `DownloadFirstByteDeadlineTests` — dort
    // liegt der gesamte B-676-Nachweis von der Regel bis zur Überwachung beieinander. Die
    // erschöpfende Matrix oben deckt das neue Ereignis trotzdem mit ab: Es steht in `boundEvents`.

    // MARK: - Was NICHT geht

    @Test func aCompletedRowNeverGoesBackwards() {
        for event in [DownloadEvent.userRequestedRetry, .claimed(attemptID: UUID())] {
            #expect(outcome(.completed, event) == .rejected(.notApplicable))
        }
    }

    @Test func aCompletedRowCannotBeCancelled() {
        // Der Nutzer wollte den Download loswerden — das ist Löschen, nicht Abbrechen. Die
        // Umdeutung geschieht bewusst eine Ebene höher, nicht in der Tabelle.
        #expect(outcome(.completed, .userRequestedCancel) == .rejected(.notApplicable))
    }

    @Test func removingAnActiveRowKeepsItsAttemptUntilThatAttemptEnds() {
        let requested = accepted(.downloading, .userRequestedRemove, attempt: attempt)
        #expect(requested?.nextStatus == .removing)
        #expect(requested?.attemptAction == .keep)

        let terminal = accepted(
            .removing, .taskCancelled(attemptID: attempt), attempt: attempt
        )
        #expect(terminal?.nextStatus == .removing)
        // Die Zeile bleibt als Barriere bestehen; nur der nachweislich beendete Versuch fällt.
        #expect(terminal?.attemptAction == .clear)
    }

    @Test func onlyFailedOrCancelledRowsCanBeRetried() {
        #expect(accepted(.failed, .userRequestedRetry)?.nextStatus == .queued)
        #expect(accepted(.cancelled, .userRequestedRetry)?.nextStatus == .queued)
        for status in [DownloadStatus.queued, .preparing, .downloading, .finishing] {
            #expect(outcome(status, .userRequestedRetry, attempt: attempt) == .rejected(.notApplicable))
        }
    }

    @Test func aMissingSourceEndsTheAttemptBeforeItStarts() {
        let failed = accepted(.queued, .sourceUnavailable)
        #expect(failed?.nextStatus == .failed)
        #expect(failed?.failureReason == .sourceUnavailable)
    }
}

extension DownloadTransitionTests {
    @Test func aTerminalRowCanPersistRemovalWhileItStillOwnsAnAlias() {
        for status in [DownloadStatus.completed, .failed, .cancelled] {
            let requested = accepted(status, .userRequestedRemove)
            #expect(requested?.nextStatus == .removing)
            #expect(requested?.attemptAction == .keep)
        }
    }
}
