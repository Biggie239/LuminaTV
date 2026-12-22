import Foundation
import Testing
import IPTVModels
@testable import IPTVSync
@testable import IPTVDownloads

@Suite struct DownloadUnifiedTransitionTests {
    @Test("Aktuelle und ältere Versuche verwenden dieselbe rollenfreie Tabelle")
    func everyAttemptUsesTheSameTransitionFunction() throws {
        let attemptID = UUID()
        let event = DownloadEvent.fileStaged(
            attemptID: attemptID, containerExtension: "mp4"
        )

        let first = DownloadAttemptTransition.outcome(
            from: .downloading, attemptID: attemptID, event: event
        )
        let second = DownloadAttemptTransition.outcome(
            from: .downloading, attemptID: attemptID, event: event
        )
        let accepted = try #require(first.accepted)

        #expect(first == second)
        #expect(accepted.nextStatus == .finishing)
        #expect(accepted.failureReason == nil)
    }

    @Test("Ein fehlender Systemauftrag wird intern ehrlich als wartender Beweis gespeichert")
    func missingTaskEntersAwaitingEvidence() throws {
        let attemptID = UUID()
        let result = DownloadAttemptTransition.outcome(
            from: .downloading,
            attemptID: attemptID,
            event: .reconciledTaskMissing(attemptID: attemptID)
        )

        #expect(try #require(result.accepted).nextStatus == .awaitingEvidence)
    }

    @Test("Interne Zustände erweitern die sichtbare Zustandsmenge nicht")
    func internalStatusesProjectToExistingVisibleStates() {
        #expect(DownloadAttemptStatus.awaitingEvidence.visibleStatus == .interrupted)
        #expect(DownloadAttemptStatus.discarding.visibleStatus(
            discardingFrom: .preempting
        ) == .preempting)
        #expect(DownloadAttemptStatus.downloading.visibleStatus == .downloading)
    }

    @Test("Dateibesitz wird ausschließlich aus dem internen Versuchszustand abgeleitet")
    func artifactOwnershipUsesAttemptStatus() {
        #expect(DownloadAttemptTransition.legalArtifacts(in: .awaitingEvidence) == [.staged])
        #expect(DownloadAttemptTransition.legalArtifacts(in: .finishing) == [.staged, .stored])
        #expect(DownloadAttemptTransition.legalArtifacts(in: .completed) == [.stored])
        #expect(DownloadAttemptTransition.legalArtifacts(in: .discarding).isEmpty)
    }
}

private extension DownloadAttemptTransitionResult {
    var accepted: DownloadAttemptTransitionOutcome? {
        guard case let .accepted(outcome) = self else { return nil }
        return outcome
    }
}
