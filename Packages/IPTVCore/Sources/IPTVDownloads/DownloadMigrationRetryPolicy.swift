import IPTVModels

public enum DownloadMigrationRetryOperation: Sendable, Equatable {
    case migration
    case noticeAcknowledgement
}

/// Der sichtbare Migrationszustand hält bei einem Fehler auch den fehlgeschlagenen Vorgang.
/// Ohne diese Information könnte derselbe Retry-Button die bereits laufende Migration statt der
/// fehlgeschlagenen Hinweis-Quittung anstoßen und dadurch dauerhaft ohne Wirkung bleiben.
public enum DownloadMigrationPresentationPhase: Sendable, Equatable {
    case running
    case ready
    case notice
    case failed(DownloadMigrationRetryOperation)

    public var retryOperation: DownloadMigrationRetryOperation? {
        guard case let .failed(operation) = self else { return nil }
        return operation
    }
}
