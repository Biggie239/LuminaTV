import Foundation
import IPTVSync

/// Zustandstypen von `ImportFlowController`, ausgelagert nach dem T-007-Muster
/// (`ImportFlowController+Progress.swift`) — reine Datentypen ohne eigenen Zustand, keine
/// Verhaltensänderung. Hält `ImportFlowController.swift` unter der SwiftLint-Dateilängengrenze.
extension ImportFlowController {
    enum Phase: Equatable {
        case running
        case finished(ImportSummary)
        case failed(message: String)
        /// W6/W7 (Produktentscheidung des Users): Abschlussbilanz einer mehrteiligen Warteschlange
        /// (>1 Quelle), sobald darin MINDESTENS EIN harter Fehlschlag ODER Teilfehler vorkam —
        /// vorher überschrieb `advanceQueueIfNeeded` `phase` bei jedem Fehlschlag sofort mit dem
        /// `.running`-Zustand der nächsten Quelle, sodass frühere Fehlschläge NIE sichtbar wurden.
        /// Bei nur einer Quelle oder wenn alles vollständig klappt, bleibt `.finished`/`.failed`
        /// unverändert (`ImportQueueTransition.summaryPhase` entscheidet).
        case queueSummary(ImportQueueSummary)
    }

    /// Ergebnis EINER abgeschlossenen Quelle — Eingabe für `advanceOrFinish`.
    enum SourceOutcome {
        case succeeded(ImportSummary)
        case failed(message: String)
        /// Die Quelle wurde während ihrer Aktualisierung gelöscht (B-616). Zählt **weder** als
        /// Erfolg noch als Fehlschlag: Sie taucht in keiner Bilanz auf, denn eine gelöschte Quelle
        /// in einer Ergebnisliste zu nennen wäre für den Nutzer nur verwirrend. Die Warteschlange
        /// läuft normal weiter.
        case sourceRemoved
    }
}

/// Beobachter eines Import-Laufs (B-894): Auf iPhone und iPad hält `ImportBackgroundRuntime`
/// damit den Import nach dem Verlassen der App am Leben. tvOS setzt keinen Beobachter.
///
/// Aufrufe kommen vom Hauptthread, in dieser Reihenfolge je Warteschlange: einmal
/// `importSourceDidBegin` je Quelle, beliebig viele `importDidReport`, genau einmal
/// `importRunDidEnd` (Ende der ganzen Warteschlange oder Abbruch in der App).
protocol ImportRunObserving: AnyObject, Sendable {
    func importSourceDidBegin(
        source: SourceSnapshot,
        position: (index: Int, total: Int),
        startKind: BackgroundImportStartKind
    )
    func importDidReport(_ event: ImportProgressEvent)
    func importRunDidEnd(succeeded: Bool)
}
