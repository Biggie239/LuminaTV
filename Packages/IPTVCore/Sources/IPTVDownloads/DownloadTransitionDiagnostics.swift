import Foundation
import OSLog
import IPTVModels

/// B-679-Diagnose, Frage ③: die Zustandsübergänge der Download-Zeilen.
///
/// **Eigener Dateischnitt, kein eigener Kanal:** Diese Zeilen gehören zu demselben `category`
/// „Downloads" wie der übrige Weg und teilen sich `downloadDiagnosticsLogger` — am Gerät bleibt
/// alles unter einem Filter. Getrennt liegt nur der Quelltext, weil `DownloadDiagnostics.swift`
/// sonst über die Längengrenze wächst; dasselbe Muster wie `DownloadRegistry+Mutation`.
///
/// **Es gilt unverändert die Entwurfsregel aus dem Kopf von `DownloadDiagnostics.swift`:** Jedes
/// Feld ist ein an der Aufrufstelle vorliegender Parameter oder stammt aus dem Ergebnis derselben
/// Transaktion. Keine Zeile nennt eine Ursache, die sie nicht beobachtet hat — und keine
/// verschweigt, was ihre Stelle beweist.

extension DownloadEvent {
    /// Der Name dieses Ereignisses im Protokoll.
    ///
    /// **Absichtlich ohne `default`** — dieselbe Regel wie bei `attemptID`: Ein neu hinzukommendes
    /// Ereignis zwingt der Compiler hier zu einer Einordnung, statt es stillschweigend als
    /// unbekannt erscheinen zu lassen.
    ///
    /// Ausschließlich feste Zeichenketten. Die Nutzdaten der Fälle — Bytes, Endungen, Gründe —
    /// bleiben draußen: Was ein Ereignis mitbringt, ist eine andere Frage als die, was die Tür
    /// daraus gemacht hat, und nur Letzteres beschreibt diese Zeile.
    var diagnosticName: String {
        switch self {
        case .userRequestedCancel: "userRequestedCancel"
        case .userRequestedRemove: "userRequestedRemove"
        case .userRequestedRetry: "userRequestedRetry"
        case .claimed: "claimed"
        case .preempted: "preempted"
        case .networkClassChangedMidTransfer: "networkClassChangedMidTransfer"
        case .preemptionRequested: "preemptionRequested"
        case .preemptionWithdrawn: "preemptionWithdrawn"
        case .suspensionRequested: "suspensionRequested"
        case .taskSuspended: "taskSuspended"
        case .parkedForOwnPlayback: "parkedForOwnPlayback"
        case .transferContended: "transferContended"
        case .resumeClaimed: "resumeClaimed"
        case .resumeRejected: "resumeRejected"
        case .firstByteDeadlineExpired: "firstByteDeadlineExpired"
        case .cellularStallConfirmed: "cellularStallConfirmed"
        case .cellularStallSuperseded: "cellularStallSuperseded"
        case .failureSupersededByNetworkChange: "failureSupersededByNetworkChange"
        case .startWillUseSynthesizedAddress: "startWillUseSynthesizedAddress"
        case .sourceUnavailable: "sourceUnavailable"
        case .taskStarted: "taskStarted"
        case .progressed: "progressed"
        case .fileStaged: "fileStaged"
        case .transferFailed: "transferFailed"
        case .taskCancelled: "taskCancelled"
        case .stored: "stored"
        case .storeFailed: "storeFailed"
        case .reconciledTaskAlive: "reconciledTaskAlive"
        case .reconciledTaskMissing: "reconciledTaskMissing"
        case .reconciledStagedFilePresent: "reconciledStagedFilePresent"
        case .reconciledStagedFileMissing: "reconciledStagedFileMissing"
        case .reconciledStoredFileMissing: "reconciledStoredFileMissing"
        }
    }
}

/// Was an der Schreibtür angeklopft hat.
///
/// **Nicht jeder Schreibweg ist ein `DownloadEvent`.** Das Löschen und sein Vollzug laufen an der
/// Übergangstabelle vorbei, sind aber Schreibvorgänge derselben Tür. Sie unter dem Namen eines
/// Ereignisses zu protokollieren, das sie nicht sind, wäre genau die Sorte Behauptung, die dieser
/// Kanal verbietet — `finalizeRemoval` ist der **Vollzug** einer gespeicherten Absicht, keine
/// Nutzeranforderung.
enum DownloadDoorOperation: Sendable, Equatable {
    case event(DownloadEvent)
    /// `remove` — die Zeile soll sofort verschwinden, sofern kein Versuch mehr in der Luft ist.
    case removeRow
    /// `finalizeRemoval` — eine bereits gespeicherte Löschabsicht wird vollzogen.
    case finalizeRemoval

    var name: String {
        switch self {
        case let .event(event): event.diagnosticName
        case .removeRow: "removeRow"
        case .finalizeRemoval: "finalizeRemoval"
        }
    }

    /// Die Versuchskennung, um die es in dieser Zeile geht.
    ///
    /// **Bewusst nicht überall `DownloadEvent.attemptID`**: Jene Eigenschaft
    /// beantwortet eine andere Frage — „an welchen bestehenden Versuch ist dieses Ereignis
    /// gebunden, gegen den die Tür prüfen muss". Für `claimed` ist die Antwort dort zu Recht
    /// `nil`: Es gibt noch keinen Versuch, das Ereignis **prägt** ihn erst.
    ///
    /// Diese Zeile fragt aber etwas anderes: „welchen Versuch betrifft dieser Vorgang". Und das
    /// ist bei `claimed` genau die frisch geprägte Kennung. Sie wegzulassen hieße, die einzige
    /// Verbindung zwischen der Zeile und ihren Folgezeilen zu kappen — `dl-begun`, `dl-noStart`
    /// und `dl-preempt` weisen sich ausschließlich über diese Kennung aus.
    var attemptID: UUID? {
        switch self {
        case let .event(.claimed(attemptID)): attemptID
        case let .event(event): event.attemptID
        // Beide betreffen die Zeile als Ganzes. Die Versuchskennung, gegen die `finalizeRemoval`
        // prüft, steht als Bedingung an der Zeile — hier etwas anderes zu behaupten, hieße den
        // Prüfwert mit einem Ereignisträger zu verwechseln.
        case .removeRow, .finalizeRemoval: nil
        }
    }

    /// Angenommener Fortschritt ist der einzige Übergang, der im laufenden Betrieb wiederholt
    /// auftritt.
    var isProgress: Bool {
        if case .event(.progressed) = self { return true }
        return false
    }
}

/// Was die Schreibtür mit einem Ereignis gemacht hat.
enum DownloadDoorOutcome: Sendable, Equatable {
    /// Der Übergang wurde vollzogen. `to == nil` heißt: Die Zeile existiert danach nicht mehr —
    /// der einzig ehrliche Wert für den Löschvollzug, wo ein Zielzustand schlicht nicht existiert.
    case accepted(to: DownloadStatus?)
    /// Die Tür hat abgewiesen; nichts wurde geschrieben. Die Abweisungsart bleibt optional, weil
    /// sie aus dem Ergebnis stammt — ein fehlender Wert wird hier nicht durch einen erfundenen
    /// ersetzt.
    case rejected(DownloadTransitionRejection?)

    var token: String {
        switch self {
        case let .accepted(to): "accepted:" + (to?.rawValue ?? "gone")
        case let .rejected(rejection): "rejected:" + (rejection?.rawValue ?? "none")
        }
    }
}

/// Ein Ereignis ist durch die eine Schreibtür gelaufen (Frage ③ aus B-679).
///
/// **Hier und nur hier**, weil `DownloadRegistry.apply` der einzige schreibende Weg ist: Eine
/// Zeile an der Tür kann keinen Übergang verpassen, auch keinen später hinzukommenden. Das ist
/// dieselbe Regel, die `dl-begun` vor die Verzweigung gestellt hat.
///
/// **`reason` stammt aus der Zeile nach dem Übergang, nicht aus dem Ereignis.** Der Unterschied
/// ist der Kern von ③: Was ein Ereignis behauptet mitzubringen, ist eine Absicht; was danach an
/// der Zeile steht, ist die persistierte Wahrheit. Bei einer Abweisung steht deshalb `none` —
/// dort wurde nichts geschrieben, also gibt es auch keinen Grund zu berichten.
///
/// **Angenommener Fortschritt wird nicht protokolliert.** Er ist der einzige Übergang, der im
/// laufenden Betrieb wiederholt auftritt — bei einem Vier-Gigabyte-Film wären das trotz der
/// Ein-Megabyte-Koaleszenz einige tausend Zeilen. Wie oft er tatsächlich schreibt, beantwortet
/// Frage ④ mit einer gezählten statt einer aufgezählten Antwort. Ein **abgewiesener** Fortschritt
/// wird sehr wohl protokolliert: Er ist selten und besagt, dass eine Meldung ihre Zeile nicht mehr
/// findet.
func logDownloadTransition(
    id: UUID, operation: DownloadDoorOperation, from: DownloadStatus?,
    outcome: DownloadDoorOutcome, reason: DownloadFailureReason?
) {
    if case .accepted = outcome, operation.isProgress { return }
    downloadDiagnosticsLogger.info(
        """
        dl-transition id=\(id, privacy: .public) \
        attempt=\(operation.attemptID?.uuidString ?? "none", privacy: .public) \
        event=\(operation.name, privacy: .public) \
        from=\(from?.rawValue ?? "gone", privacy: .public) \
        outcome=\(outcome.token, privacy: .public) \
        reason=\(reason?.rawValue ?? "none", privacy: .public)
        """
    )
}

/// Der Schreibvorgang selbst ist gescheitert — es gab **keinen** Übergang.
///
/// **Bewusst eine eigene Zeile statt eines dritten Falls in `DownloadDoorOutcome`:** Dort müsste
/// `from` einen Wert tragen, den diese Stelle nicht kennt. `from=gone` hieße „die Zeile war fort",
/// und das ist etwas völlig anderes als „nicht beobachtet". Zwei ehrliche Zeilen sind besser als
/// ein Feld mit drei Bedeutungen.
///
/// Auf `error`-Ebene: Ein gescheiterter Schreibvorgang hält den gesamten Ereignisstrom an
/// (`markTerminalEventUnprocessed`), und bisher war das von außen unsichtbar.
func logDownloadWriteFailed(id: UUID, operation: DownloadDoorOperation) {
    downloadDiagnosticsLogger.error(
        """
        dl-writeFailed id=\(id, privacy: .public) \
        attempt=\(operation.attemptID?.uuidString ?? "none", privacy: .public) \
        event=\(operation.name, privacy: .public)
        """
    )
}
