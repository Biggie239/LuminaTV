import Foundation
import IPTVModels

/// Wer dafür sorgt, dass eine Zeile ihr Ende findet.
public enum DownloadSettlementAuthority: Sendable, Equatable {
    /// Ein lebender Systemauftrag — sein Terminalereignis ist zugesagt.
    case liveTask
    /// Die laufende Start-Pipeline. Verlässt sie den Versuch, muss sie selbst vollziehen.
    case pipeline
    /// Der Auftrag hat sein einziges Terminalereignis bereits abgegeben.
    case terminalConsumed
    /// Niemand ist zuständig, weil nichts mehr aussteht.
    case none
}

extension DownloadTransition {

    /// **Wer dafür zuständig ist, dass diese Zeile ihr Ende findet.**
    ///
    /// Die Frage klingt akademisch und ist der Kern einer Fehlerklasse, die viel Nacharbeit
    /// gekostet hat: Eine Zeile, für die niemand mehr zuständig ist, wartet ewig — und blockiert
    /// als `cancelling` oder `removing` den einzigen Transfer-Platz bis zum App-Neustart.
    ///
    /// Absichtlich ohne `default`: Ein neuer Zustand muss diese Frage beantworten, bevor er
    /// übersetzt. Genau das hat vorher gefehlt — jede Aufrufstelle beantwortete sie für sich, und
    /// jede vergaß einen Fall.
    public static func settlementAuthority(for status: DownloadStatus) -> DownloadSettlementAuthority {
        switch status {
        case .downloading, .preempting:
            // Der Systemauftrag lebt; sein Terminalereignis ist zugesagt.
            .liveTask
        case .preparing, .cancelling, .removing:
            // Kein Auftrag oder keiner, der noch etwas melden wird: Wer den Ausschluss beweist,
            // vollzieht selbst. `cancelling` und `removing` können auch mit lebendem Auftrag
            // auftreten — dann prallt der Vollzug an der Tür ab und kostet nichts.
            .pipeline
        case .finishing:
            // Das Terminalereignis dieses Auftrags ist verbraucht: `fileStaged` war es.
            .terminalConsumed
        case .queued, .interrupted, .suspended, .completed, .failed, .cancelled:
            // `suspended` führt keinen Systemauftrag mehr: Das Terminalereignis war `taskSuspended`
            // bzw. `transferContended`, und es wartet nur noch die Nutzerin.
            // Niemand ist zum Vollzug verpflichtet. `queued` kann eine alte aktuelle Kennung als
            // Ziel nachgereichter Evidenz halten; beim nächsten Claim wird sie als Altversuch
            // archiviert. Das ist keine zugesagte Terminalmeldung und damit keine Autorität.
            .none
        }
    }
}
