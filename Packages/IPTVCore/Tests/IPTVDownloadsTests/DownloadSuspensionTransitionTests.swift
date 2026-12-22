import Foundation
import Testing
import IPTVModels
@testable import IPTVSync
@testable import IPTVDownloads

/// Die Zellen der Übergangstabelle für `suspended` und seine fünf Statusantworten (B-859).
///
/// **Namensliste dieser Datei** (Zusage, gegen die die Testanzahl gehalten wird):
/// 1. `suspensionRequestedMovesOnlyActiveStatesToPreempting`
/// 2. `taskSuspendedLeadsToSuspendedAndRespectsCancelRemoveAndQueue`
/// 3. `taskSuspendedIsRejectedEverywhereElse`
/// 4. `contentionInheritsTheFailureCellsButWaitsInsteadOfFailing`
/// 5. `contentionAfterARequestedSuspensionKeepsTheAttempt`
/// 6. `resumeClaimKeepsTheAttemptAndOnlyComesFromSuspended`
/// 7. `aRejectedResumeReturnsToTheQueue`
/// 8. `userIntentsOnASuspendedRow`
/// 9. `lateEvidenceOnASuspendedRow`
/// 10. `aSuspendedRowAcceptsNothingElse`
/// 11. `suspendedAnswersTheFiveStatusQuestions`
/// 12. `theSuspensionEventsAreBoundToTheirAttempt`
@Suite struct DownloadSuspensionTransitionTests {
    private let attempt = UUID()

    private func accepted(
        _ status: DownloadStatus, _ event: DownloadEvent
    ) -> DownloadTransitionOutcome? {
        guard case let .accepted(value) = DownloadTransition.outcome(
            from: status, currentAttemptID: attempt, event: event
        ) else { return nil }
        return value
    }

    private func isRejected(_ status: DownloadStatus, _ event: DownloadEvent) -> Bool {
        accepted(status, event) == nil
    }

    // MARK: - Zurückstellung anfordern und beenden

    @Test func suspensionRequestedMovesOnlyActiveStatesToPreempting() {
        let event = DownloadEvent.suspensionRequested(attemptID: attempt, reason: .accessContended)
        for status in DownloadStatus.allCases {
            switch status {
            case .downloading, .preparing:
                #expect(accepted(status, event)?.nextStatus == .preempting)
                #expect(accepted(status, event)?.attemptAction == .keep)
            default:
                #expect(isRejected(status, event), "Zustand \(status)")
            }
        }
    }

    @Test func taskSuspendedLeadsToSuspendedAndRespectsCancelRemoveAndQueue() {
        for resumable in [true, false] {
            let event = DownloadEvent.taskSuspended(attemptID: attempt, resumable: resumable)
            #expect(accepted(.preempting, event)?.nextStatus == .suspended)
            #expect(accepted(.preempting, event)?.attemptAction == .keep)
            #expect(accepted(.downloading, event)?.nextStatus == .suspended)
            #expect(accepted(.cancelling, event)?.nextStatus == .cancelled)
            #expect(accepted(.cancelling, event)?.attemptAction == .clear)
            #expect(accepted(.removing, event)?.nextStatus == .removing)
            #expect(accepted(.removing, event)?.attemptAction == .clear)
            #expect(accepted(.queued, event)?.nextStatus == .queued)
            #expect(accepted(.queued, event)?.attemptAction == .clear)
        }
    }

    @Test func taskSuspendedIsRejectedEverywhereElse() {
        let event = DownloadEvent.taskSuspended(attemptID: attempt, resumable: true)
        let accepting: Set<DownloadStatus> = [.preempting, .downloading, .cancelling, .removing, .queued]
        for status in DownloadStatus.allCases where !accepting.contains(status) {
            #expect(isRejected(status, event), "Zustand \(status)")
        }
    }

    // MARK: - Kappung durch den Anbieter

    @Test func contentionInheritsTheFailureCellsButWaitsInsteadOfFailing() {
        let event = DownloadEvent.transferContended(attemptID: attempt, resumable: true)
        // Wo der Fehlschlag die Zeile beenden würde, wartet sie.
        for status in [DownloadStatus.downloading, .preparing, .interrupted] {
            #expect(accepted(status, event)?.nextStatus == .suspended, "Zustand \(status)")
            #expect(accepted(status, event)?.attemptAction == .keep, "Zustand \(status)")
            #expect(accepted(status, event)?.failureReason == nil, "Zustand \(status)")
        }
        // Nutzerabsicht und Warteschlange erben unverändert.
        #expect(accepted(.cancelling, event)?.nextStatus == .cancelled)
        #expect(accepted(.removing, event)?.nextStatus == .removing)
        #expect(accepted(.queued, event)?.nextStatus == .queued)
        // Wo der Fehlschlag abprallt, prallt auch die Kappung ab.
        for status in [DownloadStatus.finishing, .completed, .failed, .cancelled, .suspended] {
            #expect(isRejected(status, event), "Zustand \(status)")
        }
    }

    @Test func contentionAfterARequestedSuspensionKeepsTheAttempt() {
        // Die Delegation allein ließe `preempting` nach `queued` laufen und verlöre die Kennung.
        let event = DownloadEvent.transferContended(attemptID: attempt, resumable: false)
        #expect(accepted(.preempting, event)?.nextStatus == .suspended)
        #expect(accepted(.preempting, event)?.attemptAction == .keep)
    }

    // MARK: - Fortsetzen

    @Test func resumeClaimKeepsTheAttemptAndOnlyComesFromSuspended() {
        let event = DownloadEvent.resumeClaimed(attemptID: attempt)
        #expect(accepted(.suspended, event)?.nextStatus == .preparing)
        // `keep`, nicht `archiveAndMint`: Der Fortsetzungsblock ist an diese Kennung gebunden.
        #expect(accepted(.suspended, event)?.attemptAction == .keep)
        for status in DownloadStatus.allCases where status != .suspended {
            #expect(isRejected(status, event), "Zustand \(status)")
        }
    }

    @Test func aRejectedResumeReturnsToTheQueue() {
        let event = DownloadEvent.resumeRejected(attemptID: attempt)
        for status in DownloadStatus.allCases {
            switch status {
            case .preparing, .downloading:
                #expect(accepted(status, event)?.nextStatus == .queued)
                #expect(accepted(status, event)?.attemptAction == .clear)
            default:
                #expect(isRejected(status, event), "Zustand \(status)")
            }
        }
    }

    // MARK: - Nutzer und späte Beweise

    @Test func userIntentsOnASuspendedRow() {
        #expect(accepted(.suspended, .userRequestedCancel)?.nextStatus == .cancelled)
        #expect(accepted(.suspended, .userRequestedCancel)?.attemptAction == .clear)
        #expect(accepted(.suspended, .userRequestedRemove)?.nextStatus == .removing)
        // „Jetzt fortsetzen": der Zustand bleibt, die Registry nimmt den Grund von der Zeile.
        #expect(accepted(.suspended, .userRequestedRetry)?.nextStatus == .suspended)
        #expect(accepted(.suspended, .userRequestedRetry)?.attemptAction == .keep)
    }

    @Test func lateEvidenceOnASuspendedRow() {
        let staged = accepted(.suspended, .fileStaged(attemptID: attempt, containerExtension: "mp4"))
        #expect(staged?.nextStatus == .finishing)
        #expect(staged?.attemptAction == .keep)

        let failed = accepted(.suspended, .transferFailed(attemptID: attempt, reason: .timedOut))
        #expect(failed?.nextStatus == .failed)
        #expect(failed?.failureReason == .timedOut)
        #expect(failed?.attemptAction == .clear)

        let gone = accepted(.suspended, .sourceUnavailable)
        #expect(gone?.nextStatus == .failed)
        #expect(gone?.failureReason == .sourceUnavailable)

        let alive = accepted(.suspended, .reconciledTaskAlive(attemptID: attempt))
        #expect(alive?.nextStatus == .downloading)
        #expect(alive?.attemptAction == .keep)
    }

    @Test func aSuspendedRowAcceptsNothingElse() {
        let accepting: [DownloadEvent] = [
            .userRequestedCancel, .userRequestedRemove, .userRequestedRetry,
            .resumeClaimed(attemptID: attempt),
            .fileStaged(attemptID: attempt, containerExtension: nil),
            .transferFailed(attemptID: attempt, reason: .transferFailed),
            .sourceUnavailable,
            .reconciledTaskAlive(attemptID: attempt)
        ]
        let rejecting: [DownloadEvent] = [
            .claimed(attemptID: attempt),
            .preempted(attemptID: attempt),
            .networkClassChangedMidTransfer(attemptID: attempt),
            .preemptionRequested(attemptID: attempt),
            .preemptionWithdrawn(attemptID: attempt),
            .suspensionRequested(attemptID: attempt, reason: .accessContended),
            .taskSuspended(attemptID: attempt, resumable: true),
            .transferContended(attemptID: attempt, resumable: true),
            .resumeRejected(attemptID: attempt),
            .taskStarted(attemptID: attempt, expectedByteCount: 1),
            .progressed(attemptID: attempt, byteCount: 1, expectedByteCount: 1),
            .taskCancelled(attemptID: attempt),
            .cellularStallConfirmed(attemptID: attempt),
            .reconciledTaskMissing(attemptID: attempt),
            .stored(attemptID: attempt, byteCount: 1)
        ]
        for event in accepting { #expect(!isRejected(.suspended, event), "\(event)") }
        for event in rejecting { #expect(isRejected(.suspended, event), "\(event)") }
    }

    // MARK: - Die fünf Fragen

    @Test func suspendedAnswersTheFiveStatusQuestions() {
        // 1. Darf er eine Kennung führen? Ja: Sie trägt den Fortsetzungsblock.
        #expect(DownloadTransition.carriesAttempt(.suspended))
        // 2. Welche Dateien dürfen liegen? Die Zwischenablage, falls ein Kaltstart noch eine findet.
        #expect(DownloadTransition.legalArtifacts(in: .suspended) == [.staged])
        // 3. Belegt er den Transfer-Platz? Nein: Sonst blockierte die Wartende die ganze Queue.
        #expect(!DownloadRegistry.holdsTransferSlot(.suspended))
        // 4. Führt er einen Systemauftrag? Nein: Der Auftrag ist beendet, der Block liegt im Speicher.
        #expect(!DownloadRegistry.carriesSystemAttempt(.suspended))
        // 5. Wer sorgt für sein Ende? Niemand — es wartet nur noch die Nutzerin.
        #expect(DownloadTransition.settlementAuthority(for: .suspended) == .none)
        // Folge: Er ist keine zusagepflichtige Barriere und kein Kandidat für einen Lebensauftrag.
        #expect(DownloadRegistry.lacksSettlementAuthority(.suspended))
        #expect(!DownloadRegistry.mayStillHaveLiveTask(.suspended))
    }

    @Test func theSuspensionEventsAreBoundToTheirAttempt() {
        let stale = UUID()
        let events: [DownloadEvent] = [
            .suspensionRequested(attemptID: stale, reason: .accessContended),
            .taskSuspended(attemptID: stale, resumable: true),
            .transferContended(attemptID: stale, resumable: true),
            .resumeClaimed(attemptID: stale),
            .resumeRejected(attemptID: stale)
        ]
        for status in DownloadStatus.allCases {
            for event in events {
                #expect(
                    DownloadTransition.outcome(
                        from: status, currentAttemptID: attempt, event: event
                    ) == .rejected(.staleAttempt)
                )
                #expect(event.attemptID == stale)
            }
        }
    }
}
