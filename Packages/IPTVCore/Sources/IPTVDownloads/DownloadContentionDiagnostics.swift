import Foundation
import OSLog
import IPTVModels

/// Die Spur des Urteils „Zugang wird gerade anderswo genutzt" (B-859, Diagnose B-920).
///
/// **Anlass:** Am Gerät stand eine Zeile nach einer Fahrt im Mobilfunk auf `suspended`, obwohl
/// niemand sonst den Zugang benutzt hatte. Zwei Wege führen dorthin — das Transportende (-1005
/// oder Absage nach Bytes) und die Zugangs-Wache (Stillstand nach dem ersten Byte) —, und keiner
/// hinterließ eine Zeile. Welcher es war und warum die Netzwechsel-Prüfung nicht griff, war
/// nachträglich nicht zu klären.
///
/// **Stufe `notice` statt `info`:** Der Fall tritt unterwegs auf, nicht am Kabel. `info` lebt nur
/// im Speicher und ist danach fort; `notice` landet im dauerhaften Protokoll und kommt mit einer
/// Systemdiagnose (sysdiagnose) zurück. Die Zeilen sind selten — je Transportende, je
/// abgelaufener Wache und je Netzklassenwechsel eine.
///
/// **ADR 0002 wie im ganzen Kanal** (`DownloadDiagnostics`): nur Kennungen, Zahlen,
/// Wahrheitswerte und `rawValue`s. Der Fehlercode ist eine Zahl, nie der Fehler selbst — dessen
/// `userInfo` trägt die Adresse samt Zugangsdaten.
///
/// **Zeitbezug von `class`:** In `dl-contention-watch`, `dl-contention-suspend` und
/// `dl-contention-handled` ist es die Netzklasse des Koordinators **beim Schreiben der Zeile**,
/// nicht beim Auslösen der Frist. Dazwischen liegen asynchrone Schritte; ein Wechsel dort zeigt
/// sich zuverlässig an der `dl-net`-Zeile davor.
///
/// **Keine Zeile nennt eine Ursache, die sie nicht beobachtet hat:** Hier steht, was die Stelle
/// sah und wie sie entschied — nicht, ob das Urteil stimmte.
public enum DownloadContentionDiagnostics {

    /// Das Transportende, wie der Adapter es gesehen und beurteilt hat.
    ///
    /// `errorCode` ist der `URLError`-Code als Zahl (`nil`: kein `URLError` oder Ablehnung im
    /// Erfolgsrückruf).
    /// Fällt das Urteil und schreibt die Zeile dazu — ein Aufruf, damit kein Transportende ohne
    /// Zeile urteilt.
    public static func judge(
        attemptID: UUID,
        observation: DownloadContentionCheck.Observation,
        errorCode: Int?,
        highWaterBytes: Int64
    ) -> DownloadContentionCheck.Verdict {
        let verdict = DownloadContentionCheck.verdict(
            highWaterBytes: highWaterBytes, observation: observation
        )
        logTransportEnd(
            attemptID: attemptID, observation: observation, errorCode: errorCode,
            highWaterBytes: highWaterBytes, verdict: verdict
        )
        return verdict
    }

    static func logTransportEnd(
        attemptID: UUID,
        observation: DownloadContentionCheck.Observation,
        errorCode: Int?,
        highWaterBytes: Int64,
        verdict: DownloadContentionCheck.Verdict
    ) {
        downloadDiagnosticsLogger.notice(
            """
            dl-contention-end attempt=\(attemptID, privacy: .public) \
            observed=\(observation.diagnosticLabel, privacy: .public) \
            code=\(errorCode.map(String.init) ?? "-", privacy: .public) \
            highWater=\(highWaterBytes, privacy: .public) \
            verdict=\(verdict.diagnosticLabel, privacy: .public)
            """
        )
    }
}

/// Wie der Koordinator ein Urteil `contended` des Transports aufgenommen hat.
enum DownloadContendedHandling: String, Sendable {
    /// Grenze nicht 1 — der Weg vor B-859 (Fehlschlag).
    case limitNotSingle
    /// Netzklassengrenze seit Versuchsbeginn oder offline — der Weg vor B-859.
    case networkPath
    /// An die Zurückstellung übergeben („Zugang wird gerade anderswo genutzt"). Ob die Zeile
    /// wirklich nach `suspended` ging, zeigt die folgende `dl-transition`-Zeile.
    case suspensionRequested
}

/// Was die Zugangs-Wache bei abgelaufener Frist vorfand.
enum DownloadContentionWatchOutcome: String, Sendable {
    /// Kein aktiver Versuch mit dieser Kennung oder noch keine Netzklasse bekannt.
    case attemptNotActive
    /// Offline: kein Urteil, und es wird keine neue Frist angelegt.
    case offline
    case boundarySinceStart
    /// Der Transport kennt keinen Auftrag zu dieser Kennung.
    case noTask
    case lookupFailed
    /// Die App lag seit dem Schärfen nicht durchgehend im Vordergrund (B-920): kein Urteil, neue
    /// Frist mit derselben Basislinie.
    case appPhaseChanged
    /// Die Suche fand keine aktuelle Zuordnung oder die Zeile lädt nicht.
    case noCurrentDownloadingMatch
    /// Übergabe an `suspendSilentTransfer`; den Ausgang zeigt `dl-contention-suspend`.
    case suspensionRequested
}

/// Welche Frist die stille Zurückstellung ausgelöst hat.
enum DownloadSuspensionTrigger: String, Sendable {
    /// Die Zugangs-Wache (B-859).
    case contentionWatch
    /// Die Fortschritts-Frist auf dem teuren Pfad (B-735), ohne Klassengrenze seit Versuchsbeginn.
    case progressStall
}

/// Wie `suspendSilentTransfer` ausging — jeder Ausgang genau einmal.
enum DownloadSilentSuspensionOutcome: String, Sendable {
    /// Die Registry hat die Zurückstellungsabsicht nicht übernommen.
    case requestNotAccepted
    /// Nach dem Schreibvorgang war der Versuch nicht mehr aktiv oder eine Klassengrenze lag
    /// dazwischen; die Absicht wird zurückgenommen.
    case attemptOrNetworkChanged
    /// Nach dem Schreibvorgang hatte sich die App-Lage geändert (B-920); die Absicht wird
    /// zurückgenommen und die auslösende Frist neu geschärft.
    case appPhaseChanged
    /// Auftrag abgebrochen; das terminale Ereignis führt die Zeile nach `suspended`.
    case cancelled
    /// Es kamen doch noch Bytes; die Absicht wird zurückgenommen.
    case bytesArrived
    /// Die Abbrucherlaubnis war entzogen; die Absicht wird zurückgenommen.
    case noLongerWanted
    /// Der Transport kennt keinen Auftrag; sein terminales Ereignis ist unterwegs.
    case noTask

    init(_ outcome: DownloadCancellationOutcome) {
        switch outcome {
        case .cancelled: self = .cancelled
        case .bytesArrived: self = .bytesArrived
        case .noLongerWanted: self = .noLongerWanted
        case .noTask: self = .noTask
        }
    }
}

func logDownloadSilentSuspension(
    attemptID: UUID, trigger: DownloadSuspensionTrigger, outcome: DownloadSilentSuspensionOutcome,
    networkClass: DownloadNetworkClass?, baseline: Int64
) {
    downloadDiagnosticsLogger.notice(
        """
        dl-contention-suspend attempt=\(attemptID, privacy: .public) \
        trigger=\(trigger.rawValue, privacy: .public) \
        outcome=\(outcome.rawValue, privacy: .public) \
        class=\(networkClass?.rawValue ?? "-", privacy: .public) \
        baseline=\(baseline, privacy: .public)
        """
    )
}

func logDownloadContendedHandling(
    attemptID: UUID, handling: DownloadContendedHandling,
    networkClass: DownloadNetworkClass?, bornBoundaries: UInt64?, sourceBoundaries: UInt64?
) {
    downloadDiagnosticsLogger.notice(
        """
        dl-contention-handled attempt=\(attemptID, privacy: .public) \
        handling=\(handling.rawValue, privacy: .public) \
        class=\(networkClass?.rawValue ?? "-", privacy: .public) \
        born=\(bornBoundaries.map(String.init) ?? "-", privacy: .public) \
        boundaries=\(sourceBoundaries.map(String.init) ?? "-", privacy: .public)
        """
    )
}

func logDownloadContentionWatch(
    attemptID: UUID, outcome: DownloadContentionWatchOutcome,
    networkClass: DownloadNetworkClass?, baseline: Int64, received: Int64?
) {
    downloadDiagnosticsLogger.notice(
        """
        dl-contention-watch attempt=\(attemptID, privacy: .public) \
        outcome=\(outcome.rawValue, privacy: .public) \
        class=\(networkClass?.rawValue ?? "-", privacy: .public) \
        baseline=\(baseline, privacy: .public) \
        received=\(received.map(String.init) ?? "-", privacy: .public)
        """
    )
}

extension DownloadContentionCheck.Observation {
    var diagnosticLabel: String {
        switch self {
        case let .connectionLost(hasResumeData): "connectionLost:resume=\(hasResumeData)"
        case let .responseRejected(reason): "rejected:" + reason.rawValue
        case let .cancelled(byUs, hasResumeData): "cancelled:byUs=\(byUs):resume=\(hasResumeData)"
        case .otherError: "otherError"
        }
    }
}

extension DownloadContentionCheck.Verdict {
    var diagnosticLabel: String {
        switch self {
        case .notContended: "notContended"
        case let .contended(resumable): "contended:resume=\(resumable)"
        case let .suspended(resumable): "suspended:resume=\(resumable)"
        }
    }
}
