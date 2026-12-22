import Foundation
import IPTVModels

/// Was aus der Fortschritts-Frist des **teuren** Pfads wurde (B-735 PR 2).
///
/// **Eigenes Enum statt eines geteilten mit `dl-synthWatch`**: Die
/// Geräteabnahme muss die Zweige an der Zeile unterscheiden können, und
/// `networkNoLongerUnrestricted` und `networkNoLongerExpensive` sind gegenteilige Aussagen. Ein
/// gemeinsames Enum trüge in jedem Protokoll die Hälfte seiner Fälle als toten Ballast mit.
enum DownloadProgressStallWatchOutcome: String, Sendable, Equatable {
    /// Die Frist ist scharf; der Transfer läuft weiter.
    case armed
    /// Bytes sind gewachsen — Frist mit neuer Basislinie erneut geschärft.
    case bytesGrew
    /// Kein Systemauftrag (mehr) — es gibt keine Basislinie zu schärfen.
    case noTask
    /// Der Versuch ist nicht mehr der aktive oder trägt keine Zeile mehr.
    case attemptGone
    /// Die Netzlage ist nicht mehr teuer; auf dem freien Pfad ist Stillstand kein Befund.
    case networkNoLongerExpensive
    /// Die Netz-Epoche, in der die Frist geschärft wurde, ist vorbei.
    case epochEnded
    /// Die Zeile ließ sich nicht lesen. **Keine Aussage über den Transfer** — die Frist wurde
    /// deshalb neu geschärft statt verbraucht.
    case rowUnreadable
    /// **Nicht geschärft, weil diese Zeile ihre eine Rettung in dieser Netz-Epoche schon hatte**
    /// (Nutzerentscheid 2026-08-20). Der Zweig, den die Geräteabnahme vom Requeue unterscheiden
    /// muss: Ab hier gilt wieder das Verhalten von vor diesem Eintrag.
    case budgetSpent
    /// Die Zustandsmaschine hat den Übergang abgewiesen — die Zeile ist weitergezogen.
    case notApplied
    /// Stille bewiesen, Abbruch angefordert. **Angefordert, nicht vollzogen:** Ob die Zeile
    /// wirklich nach `queued` zurückkehrt, sagt erst das terminale Ereignis.
    case cancelRequested
    /// Die App lag seit dem Schärfen nicht durchgehend im Vordergrund (B-920) — kein Urteil,
    /// die Frist wird mit derselben Basislinie neu geschärft.
    case appPhaseChanged
    /// Nach `appPhaseChanged` mit derselben Basislinie neu geschärft — kein Byte-Wachstum.
    case appPhaseRearmed
    /// Der Abbruch war nicht mehr erlaubt — durch eine Klassengrenze oder eine geänderte App-Lage
    /// (B-920). Absicht zurückgenommen, Frist neu geschärft.
    case permitWithdrawn
}

func logDownloadProgressStallWatch(
    attemptID: UUID, pool: DownloadSessionPool?, networkClass: DownloadNetworkClass?,
    outcome: DownloadProgressStallWatchOutcome, baseline: Int64? = nil
) {
    downloadDiagnosticsLogger.info(
        """
        dl-stallWatch attempt=\(attemptID, privacy: .public) \
        pool=\(pool?.rawValue ?? "none", privacy: .public) \
        net=\(networkClass?.rawValue ?? "unknown", privacy: .public) \
        outcome=\(outcome.rawValue, privacy: .public) \
        baseline=\(baseline.map(String.init) ?? "none", privacy: .public)
        """
    )
}
