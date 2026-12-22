import Foundation
import IPTVModels

public enum DownloadClaimOutcome: Sendable, Equatable {
    case claimed(DownloadSnapshot)
    case idle(reason: DownloadQueueIdleReason, shape: DownloadQueueIdleShape)
}

/// Ein vollständig bestimmter Auftrag, eine Zwischenablage in ihre endgültige Datei zu
/// verschieben. Der Zielpfad stammt aus der Registry; der Coordinator berechnet ihn nicht erneut.
public struct DownloadStagedFilePromotion: Sendable, Hashable {
    public let attemptID: UUID
    public let relativeFilePath: String
    public let expectedByteCount: Int64?

    public init(attemptID: UUID, relativeFilePath: String, expectedByteCount: Int64?) {
        self.attemptID = attemptID
        self.relativeFilePath = relativeFilePath
        self.expectedByteCount = expectedByteCount
    }
}

/// Was ein Ereignis bewirkt hat — inklusive der Dateien und Systemaufträge, die der Aufrufer
/// danach bereinigen muss.
public struct DownloadApplyResult: Sendable, Equatable {
    public let accepted: Bool
    public let rejection: DownloadTransitionRejection?
    /// Konkrete Verschiebungen aus der Zwischen- in die Endablage.
    public let stagedFilesToPromote: Set<DownloadStagedFilePromotion>
    /// Konkrete Zwischenablagen, die nach dem atomaren Schreibvorgang niemandem mehr gehören.
    public let stagedAttemptIDsToRemove: Set<UUID>
    /// Konkrete Enddateien, die nach dem atomaren Schreibvorgang niemandem mehr gehören.
    public let storedFilePathsToRemove: Set<String>
    /// Noch lebende Konkurrenten, die erst NACH dem Speichern beendet werden dürfen.
    public let attemptIDsToCancel: Set<UUID>
    public let snapshot: DownloadSnapshot?
    /// Der Zustand vor diesem Übergang — aus derselben Transaktion, nicht aus einem zweiten
    /// Lesen. `nil`, wenn es die Zeile gar nicht mehr gibt.
    public let fromStatus: DownloadStatus?

    init(
        accepted: Bool,
        rejection: DownloadTransitionRejection?,
        stagedFilesToPromote: Set<DownloadStagedFilePromotion> = [],
        stagedAttemptIDsToRemove: Set<UUID> = [],
        storedFilePathsToRemove: Set<String> = [],
        attemptIDsToCancel: Set<UUID> = [],
        snapshot: DownloadSnapshot?,
        fromStatus: DownloadStatus?
    ) {
        self.accepted = accepted
        self.rejection = rejection
        self.stagedFilesToPromote = stagedFilesToPromote
        self.stagedAttemptIDsToRemove = stagedAttemptIDsToRemove
        self.storedFilePathsToRemove = storedFilePathsToRemove
        self.attemptIDsToCancel = attemptIDsToCancel
        self.snapshot = snapshot
        self.fromStatus = fromStatus
    }
}

/// Das atomare Registry-Ergebnis eines Lösch-Tipps.
enum DownloadRemovalRequestResult: Sendable, Equatable {
    case removalIntentStored(DownloadApplyResult)
    case rowRemoved(DownloadApplyResult)
    case rejected(DownloadApplyResult)
}
