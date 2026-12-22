import Foundation
import Testing
import IPTVModels
@testable import IPTVSync
@testable import IPTVDownloads

/// Die Rücknahme einer gegenstandslos gewordenen Verdrängung (B-624).
///
/// Der Scheduler entscheidet über die Verdrängung, **bevor** er sie speichert; das Speichern gibt
/// den Aktor frei. Kippt die Netzlage in dieser Lücke zurück auf erlaubt, wäre der Abbruch falsch:
/// Er tötet einen gesunden Transfer und verwirft dessen Teilfortschritt. Der Rückweg macht den
/// bereits gespeicherten Wunsch rückgängig, statt ihn auszuführen.
///
/// Eigene Suite statt weiterer Zeilen in `DownloadTransitionTests`: Jene Datei ist bereits an der
/// Längengrenze, und diese Regel hat ihre eigene Geschichte.
@Suite struct DownloadPreemptionWithdrawalTests {
    private let attempt = UUID()

    private func outcome(
        _ status: DownloadStatus, attempt: UUID? = nil
    ) -> DownloadTransitionResult {
        DownloadTransition.outcome(
            from: status, currentAttemptID: attempt,
            event: .preemptionWithdrawn(attemptID: self.attempt)
        )
    }

    @Test func aWithdrawnPreemptionReturnsToDownloadingWithoutLosingAnything() throws {
        guard case let .accepted(withdrawn) = outcome(.preempting, attempt: attempt) else {
            Issue.record("Die Rücknahme muss aus `preempting` heraus greifen.")
            return
        }
        #expect(withdrawn.nextStatus == .downloading)
        // Beides ist der Kern: Der Auftrag lief die ganze Zeit weiter, also darf weder seine
        // Kennung noch seine Zwischenablage angetastet werden.
        #expect(withdrawn.attemptAction == .keep)
        #expect(withdrawn.failureReason == nil)
    }

    @Test func aWithdrawalArrivingTooLateChangesNothing() {
        // Die Sicherheit des Rückwegs ruht allein darauf, dass die Rücknahme ANSTELLE des
        // Abbruchs geschieht — von uns ist also nie ein `taskCancelled` unterwegs. Hat eine
        // Transportmeldung die Zeile inzwischen aus `preempting` herausgeführt, muss die
        // Rücknahme wirkungslos abprallen, sonst holte sie einen beendeten Auftrag zurück.
        #expect(outcome(.finishing, attempt: attempt) == .rejected(.notApplicable))
        #expect(outcome(.cancelling, attempt: attempt) == .rejected(.notApplicable))
        #expect(outcome(.removing, attempt: attempt) == .rejected(.notApplicable))
        #expect(outcome(.interrupted, attempt: attempt) == .rejected(.notApplicable))
        // Aus dem Laden selbst gibt es nichts zurückzunehmen.
        #expect(outcome(.downloading, attempt: attempt) == .rejected(.notApplicable))
        // Und nach einem Terminalereignis trägt die Zeile den Versuch nicht mehr — dieselbe Tür,
        // anderer Grund.
        #expect(outcome(.queued) == .rejected(.staleAttempt))
        #expect(outcome(.failed) == .rejected(.staleAttempt))
    }

    @Test func onlyTheOwningAttemptCanWithdraw() {
        // Ein überholter Durchlauf darf die Verdrängung eines FREMDEN Versuchs nicht zurücknehmen.
        #expect(outcome(.preempting, attempt: UUID()) == .rejected(.staleAttempt))
    }
}
