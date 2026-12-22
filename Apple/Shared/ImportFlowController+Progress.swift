import Foundation
import IPTVMetadata
import IPTVModels
import IPTVSync

/// Zustand einer einzelnen Import-Stufe für `ImportProgressScreen`. Entsteht dynamisch aus den
/// vom `SourceImporter` gemeldeten `ImportProgressEvent`s (siehe `ImportFlowController.apply`) —
/// NICHT hart nach `SourceKind` verdrahtet: eine M3U-Quelle meldet nur `.channels`/`.epg` und
/// zeigt deshalb automatisch nur zwei Zeilen, eine Xtream-Quelle alle vier, in Melde-Reihenfolge.
struct ImportStageRowState: Identifiable, Equatable {
    enum Status: Equatable {
        case pending
        case running
        case done(count: Int)
        case skipped

        /// `.done`/`.skipped` sind TERMINAL (B-414) — siehe Guard-Doc an
        /// `ImportFlowController.apply(_:to:)` für die volle Begründung/Matrix.
        var isTerminal: Bool {
            switch self {
            case .done, .skipped: true
            case .pending, .running: false
            }
        }
    }

    let stage: ImportStage
    var status: Status
    /// Kumulierter Zwischenstand einer noch laufenden Stufe (B-414, `.stageProgress`) — nur
    /// während `status == .running` aussagekräftig. Wird bei jedem NICHT-Progress-Event für
    /// dieselbe Stufe auf `nil` zurückgesetzt (siehe `apply(_:to:)`), damit nach Abschluss oder
    /// bei einem erneuten Lauf derselben Stufe kein alter Zähler hängen bleibt.
    var progressCount: Int?

    var id: ImportStage { stage }
}

/// Fortschritts-Übersetzung des Import-Overlays. Ausgelagert aus `ImportFlowController.swift`
/// nach dem T-007-Muster; keine Verhaltensänderung.
extension ImportFlowController {
    /// Jede festgeschriebene Katalogstufe (Live, Filme, Serien) erhöht die Zahl.
    func noteCatalogStageCommitted() {
        guard let sourceID = source?.id else { return }
        didNoteCatalogChangeThisRun = true
        DetailCatalogGeneration.shared.bump(sourceID: sourceID)
        onCatalogDidUpdate?(sourceID)
    }

    /// Erfolg, Abbruch und Fehler nur, wenn in diesem Lauf noch keine Stufe umgelegt wurde.
    func noteCatalogMayHaveChanged() {
        guard !didNoteCatalogChangeThisRun else { return }
        noteCatalogStageCommitted()
    }

    /// Quelltyp des laufenden Imports — steuert im Screen nur die Zeilen-Beschriftung
    /// (Xtream „Live" vs. M3U „Kanäle" für dieselbe `.channels`-Stufe), keine Verzweigung
    /// in der Zustands-Logik selbst.
    var sourceKind: SourceKind? { source?.kind }

    /// Name der laufenden Quelle — für die Kopfzeile im Screen (`ImportProgressScreen.header`).
    var sourceDisplayName: String? { source?.displayName }

    /// Pure Zustands-Mapping-Funktion. Terminale Stufen bleiben terminal, weil die Event-Hops
    /// aus dem Import-Task den MainActor nicht zwingend in Sende-Reihenfolge erreichen.
    static func apply(_ event: ImportProgressEvent, to states: [ImportStageRowState]) -> [ImportStageRowState] {
        var states = states
        let stage: ImportStage
        let status: ImportStageRowState.Status
        var progressCount: Int?
        switch event {
        case .stageStarted(let eventStage):
            stage = eventStage
            status = .running
        case .stageCompleted(let eventStage, let count):
            stage = eventStage
            status = .done(count: count)
        case .stageSkipped(let eventStage):
            stage = eventStage
            status = .skipped
        case .stageProgress(let eventStage, let count):
            stage = eventStage
            status = .running
            progressCount = count
        }

        if let index = states.firstIndex(where: { $0.stage == stage }) {
            guard !states[index].status.isTerminal else { return states }
            states[index].status = status
            states[index].progressCount = progressCount
        } else {
            states.append(ImportStageRowState(stage: stage, status: status, progressCount: progressCount))
        }
        return states
    }

    /// B-667: Der Rückfallzweig zeigte bis hierher `localizedDescription` — fremden Text, der die
    /// Anbieteradresse samt Zugangsdaten tragen kann (ADR 0002). Jetzt gemeinsame Positivliste,
    /// sonst neutraler Satz plus Zahlencode.
    ///
    /// B-738: `ActivityQuiesced` lief bis hierher ungeprüft in den generischen Fallback und zeigte
    /// „fremder Bereich <Zahl>" — technisch sanitisiert, aber am eigentlichen Grund (ein Reset
    /// läuft oder ist unvollständig) vorbei. Der bereits abgenommene Reset-Satz aus
    /// `ResetBlockedStartBanner` sagt das Richtige.
    static func errorMessage(for error: Error) -> String {
        if let quiesced = error as? ActivityQuiesced {
            return ActivityQuiesceReasonText.string(for: quiesced.reason)
        }
        if let importError = error as? ImportError {
            return importError.userMessage
        }
        return UserFacingErrorText.message(
            for: error,
            fallback: String(localized: "Der Import ist fehlgeschlagen.")
        )
    }
}
