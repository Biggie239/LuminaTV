import Foundation
import IPTVModels

/// Was beim Start über eine Zeile **beobachtet** wurde — Platte und Auftragsliste, sonst nichts.
///
/// Die Sonden trennen das Messen vom Entscheiden: Der Abgleich selbst ist dadurch eine reine
/// Rechnung, die über alle Zustände × Sondenkombinationen erschöpfend prüfbar ist, ohne ein
/// einziges Dateisystem anzufassen.
struct DownloadReconcileProbe: Sendable, Equatable {
    let stagedFileExists: Bool
    let taskIsAlive: Bool
    /// Bytes der Endablage laut Platte. **`0` heißt „nicht vorhanden oder leer"** — beides ist
    /// dasselbe Ergebnis, denn eine leere Datei ist kein Film, und die Ablage weist sie ohnehin ab.
    let storedByteCount: Int64

    init(stagedFileExists: Bool = false, taskIsAlive: Bool = false, storedByteCount: Int64 = 0) {
        self.stagedFileExists = stagedFileExists
        self.taskIsAlive = taskIsAlive
        self.storedByteCount = storedByteCount
    }
}

/// Was mit einer Zeile beim Start geschieht: höchstens ein Ereignis, danach vielleicht die
/// Abschluss-Pipeline.
struct DownloadReconcileStep: Sendable, Equatable {
    let event: DownloadEvent?
    let runsFinishPipeline: Bool
    let cancelsTask: Bool

    init(event: DownloadEvent?, runsFinishPipeline: Bool, cancelsTask: Bool = false) {
        self.event = event
        self.runsFinishPipeline = runsFinishPipeline
        self.cancelsTask = cancelsTask
    }

    static let none = DownloadReconcileStep(event: nil, runsFinishPipeline: false)
}

/// Der Startabgleich als reine Rechnung.
///
/// **Die Zwischenablage schlägt den lebenden Auftrag.** Das ist die tragende Regel und gilt in
/// `preparing` wie in `downloading`: Die übernommene Datei ist der Beweis, dass der Transfer
/// fertig wurde — ein zusätzlich gemeldeter Auftrag ist dann bestenfalls ein Nachzügler, der
/// ohnehin abgebrochen wird. Andersherum entschieden würde ein vollständiger Film verworfen und
/// erneut geladen.
///
/// **Die Umkehrung gilt jedoch nicht:** Eine fehlende Datei beweist nichts. Sie entsteht auch,
/// wenn der Transfer längst fertig ist und nur seine Abschlussmeldung den Abgleich noch nicht
/// erreicht hat — der Auftrag ist dann bereits aus der Liste verschwunden, die Datei noch nicht
/// übernommen. Deshalb erklärt ein abgerissener `downloading`-Transfer die Zeile für
/// `interrupted` und **behält seine Versuchskennung**, statt ein Scheitern zu behaupten, für das
/// die Evidenz fehlt. Nur `cancelling` darf terminal werden: Dort ist das Verwerfen die Absicht.
///
/// `preparing` und `preempting` kehren dabei automatisch nach `queued` zurück, behalten dort aber
/// ihre Kennung als Ziel eines nachgereichten Kaltstart-Ereignisses. Prägt der Scheduler danach
/// einen Ersatz, archiviert die Registry die alte Kennung atomar. Ein weiterer Startabgleich kann
/// deshalb auch mehrere inzwischen sichtbare Altdateien oder wieder aufgetauchte Altaufträge
/// sicher zuordnen, ohne die Korrektheit an eine flüchtige Puffergrenze zu binden.
enum DownloadReconcilePlan {

    static func step(
        for snapshot: DownloadSnapshot, probe: DownloadReconcileProbe
    ) -> DownloadReconcileStep {
        switch snapshot.status {
        case .queued:
            // Gewöhnlich ohne Versuch. Nach B-641 kann hier aber die Kennung eines soeben
            // abgeglichenen Startfensters stehen; dann gelten Datei und Auftrag weiterhin als
            // Beweis für genau diesen Versuch.
            guard let attemptID = snapshot.currentAttemptID else { return .none }
            return activeStep(.queued, attemptID: attemptID, probe: probe)
        case .failed, .cancelled, .removing:
            // Die Reste der Endzustände erledigt der Kehraus.
            return .none
        case .completed:
            return completedStep(for: snapshot, probe: probe)
        case .preparing, .downloading, .interrupted, .preempting, .suspended, .cancelling,
             .finishing:
            // Ohne Versuch gibt es nichts, woran ein Ereignis gebunden werden könnte. Der Fall
            // kann nicht entstehen — jeder aktive Zustand prägt seinen Versuch in derselben
            // Transaktion —, und geraten wird hier trotzdem nicht.
            guard let attemptID = snapshot.currentAttemptID else { return .none }
            return activeStep(snapshot.status, attemptID: attemptID, probe: probe)
        }
    }

    // Die Fallunterscheidung beschreibt die vollständige, testbare Abgleichmatrix.
    // swiftlint:disable:next cyclomatic_complexity
    private static func activeStep(
        _ status: DownloadStatus, attemptID: UUID, probe: DownloadReconcileProbe
    ) -> DownloadReconcileStep {
        switch status {
        case .queued, .suspended:
            // **`suspended` liest sich wie `queued` mit gehaltener Kennung** (B-859): Wartend ist
            // der Normalfall. Nach einem Kaltstart ist der Fortsetzungsblock weg (nur
            // Prozessspeicher) und der Auftrag beendet — die Zeile bleibt, wo sie ist, und beim
            // Fortsetzen beginnt `begin` ohne Block frisch. Gefunden wird nur das Ungewöhnliche: eine
            // fertig gewordene Datei oder ein Auftrag mit dieser Kennung, der doch lebt. Nie ein
            // `reconciledTaskMissing`: Die Ungewissheit „fertig oder abgerissen?" gibt es hier nicht.
            return queuedStep(attemptID: attemptID, probe: probe)
        case .preparing:
            if probe.stagedFileExists {
                // Der Transfer war fertig, bevor sein Start vermerkt werden konnte.
                return staged(attemptID)
            }
            if probe.taskIsAlive {
                // Adoption: Der Prozess starb zwischen `resume` und dem Vermerk.
                return DownloadReconcileStep(
                    event: .reconciledTaskAlive(attemptID: attemptID), runsFinishPipeline: false
                )
            }
            return DownloadReconcileStep(
                event: .reconciledTaskMissing(attemptID: attemptID), runsFinishPipeline: false
            )
        case .downloading:
            if probe.stagedFileExists { return staged(attemptID) }
            // Der Transfer läuft weiter — kein Ereignis, keine Behauptung.
            if probe.taskIsAlive { return .none }
            // Nie ein stiller Neuversuch: Ein abgerissener Transfer wird sichtbar, damit die
            // Nutzerin entscheidet, ob er das Datenvolumen noch einmal wert ist.
            return DownloadReconcileStep(
                event: .reconciledTaskMissing(attemptID: attemptID), runsFinishPipeline: false
            )
        case .interrupted:
            // Ein späterer Start findet den Beweis hier vielleicht doch vor: Die Meldung kam nach
            // dem letzten Abgleich, aber die Datei liegt. Fehlt sie weiterhin, bleibt die Zeile
            // unterbrochen — ein zweiter Abgleich macht aus derselben Ungewissheit keine neue
            // Erkenntnis, und die Entscheidung gehört ohnehin der Nutzerin.
            return probe.stagedFileExists ? staged(attemptID) : .none
        case .preempting, .cancelling:
            if probe.stagedFileExists { return staged(attemptID) }
            if probe.taskIsAlive {
                return DownloadReconcileStep(event: nil, runsFinishPipeline: false, cancelsTask: true)
            }
            return DownloadReconcileStep(
                event: .reconciledTaskMissing(attemptID: attemptID), runsFinishPipeline: false
            )
        case .finishing:
            if probe.stagedFileExists {
                return DownloadReconcileStep(
                    event: .reconciledStagedFilePresent(attemptID: attemptID),
                    runsFinishPipeline: true
                )
            }
            if probe.storedByteCount > 0 {
                // Der Absturz lag mitten im Verschieben: Die Enddatei ist schon da, ihr Vermerk
                // noch nicht. Die Ablage erkennt das und liefert die Größe nach — deshalb hier
                // kein Ereignis, sondern direkt die Pipeline.
                return DownloadReconcileStep(event: nil, runsFinishPipeline: true)
            }
            return DownloadReconcileStep(
                event: .reconciledStagedFileMissing(attemptID: attemptID), runsFinishPipeline: false
            )
        case .completed, .failed, .cancelled, .removing:
            return .none
        }
    }

    private static func queuedStep(
        attemptID: UUID, probe: DownloadReconcileProbe
    ) -> DownloadReconcileStep {
        if probe.stagedFileExists { return staged(attemptID) }
        if probe.taskIsAlive {
            return DownloadReconcileStep(
                event: .reconciledTaskAlive(attemptID: attemptID), runsFinishPipeline: false
            )
        }
        // Kein neues `reconciledTaskMissing`: Die Kennung steht bereits genau wegen dieses
        // Befunds hier. Beim nächsten Claim wird sie atomar als Altversuch archiviert.
        return .none
    }

    private static func staged(_ attemptID: UUID) -> DownloadReconcileStep {
        // Ohne Antwortkontext — der Prozess starb, bevor die Antwort ausgewertet war. Die Endung
        // holt sich die Tür aus dem Katalogwert der Zeile.
        DownloadReconcileStep(
            event: .fileStaged(attemptID: attemptID, containerExtension: nil),
            runsFinishPipeline: true
        )
    }

    /// Eine fertige Zeile ohne ihre Datei — oder mit einer, deren Größe nicht zur zugesagten passt
    /// — ist eine Lüge in der Liste.
    ///
    /// Der Fall entsteht real: Der lokale Store liegt in Application Support und wird von
    /// iOS-Backups erfasst, die Filmdateien dagegen nicht. Nach einer Wiederherstellung steht die
    /// Zeile also da, ohne dass es die Datei je auf diesem Gerät gab. Sichtbar zu scheitern ist
    /// die einzige ehrliche Antwort; „Verfügbar offline" wäre ein Vertrauensbruch.
    private static func completedStep(
        for snapshot: DownloadSnapshot, probe: DownloadReconcileProbe
    ) -> DownloadReconcileStep {
        let sizeMatches = snapshot.byteCount <= 0 || probe.storedByteCount == snapshot.byteCount
        guard probe.storedByteCount > 0, sizeMatches else {
            return DownloadReconcileStep(
                event: .reconciledStoredFileMissing, runsFinishPipeline: false
            )
        }
        return .none
    }
}
