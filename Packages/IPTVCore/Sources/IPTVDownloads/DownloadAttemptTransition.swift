import Foundation
import IPTVModels

struct DownloadAttemptTransitionOutcome: Sendable, Equatable {
    let nextStatus: DownloadAttemptStatus
    let failureReason: DownloadFailureReason?
}

enum DownloadAttemptTransitionResult: Sendable, Equatable {
    case accepted(DownloadAttemptTransitionOutcome)
    case rejected(DownloadTransitionRejection)
}

/// Die rollenfreie Versuchstür. Aktuelle und ältere Versuche reichen ausschließlich ihren eigenen
/// Zustand, ihre Kennung und dasselbe Ereignis ein; Elternwahl und Kandidatenarbitration liegen
/// danach in der Registry, nicht in einer zweiten Übergangstabelle.
enum DownloadAttemptTransition {
    static func outcome(
        from status: DownloadAttemptStatus,
        attemptID: UUID,
        event: DownloadEvent
    ) -> DownloadAttemptTransitionResult {
        guard status != .discarding else { return .rejected(.notApplicable) }
        if status == .finishing, case .fileStaged = event {
            return .accepted(DownloadAttemptTransitionOutcome(
                nextStatus: .finishing, failureReason: nil
            ))
        }
        switch DownloadTransition.outcome(
            from: status.visibleStatus,
            currentAttemptID: attemptID,
            event: event
        ) {
        case let .rejected(rejection):
            return .rejected(rejection)
        case let .accepted(outcome):
            return .accepted(DownloadAttemptTransitionOutcome(
                nextStatus: internalStatus(for: outcome.nextStatus),
                failureReason: outcome.failureReason
            ))
        }
    }

    static func legalArtifacts(in status: DownloadAttemptStatus) -> Set<DownloadArtifact> {
        guard status != .discarding else { return [] }
        return DownloadTransition.legalArtifacts(in: status.visibleStatus)
    }

    private static func internalStatus(for visibleStatus: DownloadStatus) -> DownloadAttemptStatus {
        if visibleStatus == .interrupted { return .awaitingEvidence }
        return DownloadAttemptStatus(rawValue: visibleStatus.rawValue) ?? .failed
    }
}

extension DownloadAttemptStatus {
    var visibleStatus: DownloadStatus {
        visibleStatus(discardingFrom: nil)
    }

    func visibleStatus(discardingFrom previous: DownloadAttemptStatus?) -> DownloadStatus {
        switch self {
        case .awaitingEvidence:
            return .interrupted
        case .discarding:
            return previous?.visibleStatus ?? .interrupted
        case .queued, .preparing, .downloading, .interrupted, .preempting, .suspended,
             .cancelling, .removing, .finishing, .completed, .failed, .cancelled:
            return DownloadStatus(rawValue: rawValue) ?? .failed
        }
    }
}
