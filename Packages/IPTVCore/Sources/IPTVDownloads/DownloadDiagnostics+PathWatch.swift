import Foundation
import IPTVModels

/// Was aus einer Fortschritts-Frist nach dem Wechsel auf `unrestricted` wurde (B-735).
enum DownloadSynthesizedPathWatchOutcome: String, Sendable, Equatable {
    /// Die Frist ist scharf; der Transfer läuft weiter.
    case armed
    /// Bytes sind gewachsen — Frist mit neuer Basislinie erneut geschärft.
    case bytesGrew
    /// Kein Systemauftrag (mehr).
    case noTask
    /// Der Versuch ist nicht mehr der aktive oder trägt keine Zeile mehr.
    case attemptGone
    /// Die Netzlage ist nicht mehr unbeschränkt; die synthetisierte Adresse darf weiterlaufen.
    case networkNoLongerUnrestricted
    /// Die Netz-Epoche, in der die Frist geschärft wurde, ist vorbei.
    case epochEnded
    /// Die Zeile ließ sich nicht lesen. **Keine Aussage über den Transfer** — die Frist wurde
    /// deshalb neu geschärft statt verbraucht.
    case rowUnreadable
}

func logDownloadSynthesizedPathWatch(
    attemptID: UUID, pool: DownloadSessionPool?, networkClass: DownloadNetworkClass?,
    outcome: DownloadSynthesizedPathWatchOutcome, baseline: Int64? = nil
) {
    downloadDiagnosticsLogger.info(
        """
        dl-synthWatch attempt=\(attemptID, privacy: .public) \
        pool=\(pool?.rawValue ?? "none", privacy: .public) \
        net=\(networkClass?.rawValue ?? "unknown", privacy: .public) \
        outcome=\(outcome.rawValue, privacy: .public) \
        baseline=\(baseline.map(String.init) ?? "none", privacy: .public)
        """
    )
}

/// Kostenlose Auskunft aus den Antwortköpfen, ohne Werte (B-735 / B-740, ADR 0002).
public func logDownloadResumeHints(attemptID: UUID, hints: DownloadResumeHints) {
    downloadDiagnosticsLogger.info(
        """
        dl-resumeHints attempt=\(attemptID, privacy: .public) \
        acceptRanges=\(hints.supportsPartialRequests, privacy: .public) \
        etag=\(hints.hasEntityTag, privacy: .public) \
        lastModified=\(hints.hasLastModified, privacy: .public)
        """
    )
}
