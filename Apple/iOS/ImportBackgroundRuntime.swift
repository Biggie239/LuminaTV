import BackgroundTasks
import Foundation
import IPTVModels
import IPTVSync
import os
import Synchronization

/// **Hintergrund-Import (B-894, Weg B, ADR 0011).** Hält einen Import-Lauf mit einem
/// `BGContinuedProcessingTask` am Leben, wenn der Nutzer die App verlässt. Das System zeigt den
/// Fortschritt dabei selbst als Live Activity (Dynamic Island, Sperrbildschirm) — Titel,
/// Untertitel und Fortschritt kommen von hier, die Fläche gehört Apple.
///
/// **Ein Auftrag je Warteschlange:** Die erste Quelle meldet ihn an, jede weitere schreibt nur
/// Text und Fortschritt fort. Im Hintergrund dürfte die nächste Quelle keinen neuen Auftrag mehr
/// anmelden — Apple verlangt dafür eine Nutzeraktion im Vordergrund.
///
/// **Ablauf heißt nicht Abbruch.** Der Ablauf-Handler feuert, wenn das System den Auftrag beendet
/// (Ressourcen, stehender Fortschritt) ODER der Nutzer in Apples Anzeige abbricht; beide Fälle
/// lassen sich dort nicht unterscheiden. Der Import wird deshalb nicht abgebrochen: Der Auftrag
/// wird abgeschlossen, das System friert die App ein, und beim Öffnen läuft der Import weiter
/// (Nutzerentscheid E3). Ob Apples „Abbrechen" stattdessen den Import beenden soll, klärt die
/// TestFlight-Abnahme (Plan Abschnitt 19).
///
/// Thread-Modell: Alle Zustände liegen hinter einer Sperre. Die Aufrufe des Controllers kommen vom
/// Hauptthread, der Start- und der Ablauf-Handler des Systems von einer eigenen Warteschlange, die
/// Schranke des Playlist-Transfers liest `isCarrierActive` von beliebigen Threads.
final class ImportBackgroundRuntime: ImportRunObserving, Sendable {
    static let shared = ImportBackgroundRuntime()

    /// Muss zum Platzhalter `de.lokalwerk.iptv.ios.import.*` in `BGTaskSchedulerPermittedIdentifiers`
    /// (Apple/iOS/Info.plist) passen.
    private static let identifierPrefix = "de.lokalwerk.iptv.ios.import."
    private static let logger = Logger(subsystem: "de.lokalwerk.iptv", category: "Import.Background")

    /// Der Systemauftrag ist nicht `Sendable`. Zugriffe auf seine Eigenschaften laufen nur unter
    /// der Sperre; `updateTitle`, `progress` und `setTaskCompleted` sind laut Apple threadsicher.
    private final class TaskBox: @unchecked Sendable {
        let task: BGContinuedProcessingTask
        init(_ task: BGContinuedProcessingTask) { self.task = task }
    }

    private struct State {
        /// Kennung des angemeldeten Auftrags; gesetzt ab der Anmeldung bis zum Ende des Laufs.
        var identifier: String?
        /// Der laufende Systemauftrag; `nil` vor dem Start durch das System und nach dem Ablauf.
        var task: TaskBox?
        var progress: BackgroundImportProgress?
        var startKind: BackgroundImportStartKind = .firstImport
        var sourceKind: SourceKind = .xtream
    }

    private let state = Mutex(State())

    /// Ob gerade ein Systemauftrag die Laufzeit trägt. Liest die Vordergrund-Schranke (B-744).
    var isCarrierActive: Bool { state.withLock { $0.task != nil } }

    // MARK: - ImportRunObserving

    func importSourceDidBegin(
        source: SourceSnapshot,
        position: (index: Int, total: Int),
        startKind: BackgroundImportStartKind
    ) {
        guard BackgroundImportReleaseGate.isOfferedInThisBuild else { return }
        let neueKennung = Self.identifierPrefix + UUID().uuidString
        let anmelden = state.withLock { stand -> Bool in
            if stand.identifier != nil, var progress = stand.progress {
                // Nächste Quelle derselben Warteschlange: Text und Fortschritt fortschreiben.
                progress.advance(to: source.kind, sourceIndex: position.index, sourceCount: position.total)
                stand.progress = progress
                stand.sourceKind = source.kind
                return false
            }
            stand = State()
            stand.identifier = neueKennung
            stand.progress = BackgroundImportProgress(
                sourceKind: source.kind, sourceIndex: position.index, sourceCount: position.total
            )
            stand.startKind = startKind
            stand.sourceKind = source.kind
            return true
        }
        guard anmelden else {
            publish()
            return
        }
        submit(identifier: neueKennung, startKind: startKind)
    }

    func importDidReport(_ event: ImportProgressEvent) {
        let geändert = state.withLock { stand -> Bool in
            guard var progress = stand.progress else { return false }
            let vorher = progress
            progress.apply(event)
            stand.progress = progress
            return progress != vorher
        }
        if geändert { publish() }
    }

    func importRunDidEnd(succeeded: Bool) {
        let box = state.withLock { stand -> TaskBox? in
            let box = stand.task
            stand = State()
            return box
        }
        guard let task = box?.task else { return }
        task.progress.completedUnitCount = task.progress.totalUnitCount
        task.setTaskCompleted(success: succeeded)
        Self.logger.notice("Hintergrund-Auftrag beendet, Erfolg \(succeeded, privacy: .public)")
    }

    // MARK: - Systemauftrag

    private func submit(identifier: String, startKind: BackgroundImportStartKind) {
        // Jede Kennung wird genau einmal angemeldet — Apple beendet die App bei einer zweiten
        // Anmeldung derselben Kennung. Deshalb trägt jede eine frische UUID.
        let angemeldet = BGTaskScheduler.shared.register(forTaskWithIdentifier: identifier, using: nil) { [self] task in
            attach(task, identifier: identifier)
        }
        guard angemeldet else {
            Self.logger.error("Hintergrund-Auftrag nicht angemeldet (Kennung nicht erlaubt)")
            clearIfCurrent(identifier)
            return
        }
        let request = BGContinuedProcessingTaskRequest(
            identifier: identifier,
            title: Self.title(for: startKind),
            subtitle: String(localized: "Wird vorbereitet …")
        )
        // Sofort oder gar nicht: Ein später nachgereichter Auftrag würde einen Import anzeigen,
        // der längst im Vordergrund weiterläuft oder schon fertig ist.
        request.strategy = .fail
        do {
            try BGTaskScheduler.shared.submit(request)
        } catch {
            // Kein Fehler für den Nutzer: Der Import läuft wie vor B-894 im Vordergrund weiter.
            // Typisch im Simulator („not available on this platform") und ohne Nutzeraktion.
            Self.logger.notice("Hintergrund-Auftrag nicht verfügbar: \(String(describing: error), privacy: .public)")
            clearIfCurrent(identifier)
        }
    }

    private func attach(_ task: BGTask, identifier: String) {
        guard let task = task as? BGContinuedProcessingTask else {
            task.setTaskCompleted(success: false)
            return
        }
        let box = TaskBox(task)
        let aktuell = state.withLock { stand -> Bool in
            guard stand.identifier == identifier else { return false }
            stand.task = box
            return true
        }
        guard aktuell else {
            // Der Lauf war schon zu Ende, bevor das System den Auftrag startete.
            task.setTaskCompleted(success: true)
            return
        }
        task.expirationHandler = { [self] in
            let warAktuell = state.withLock { stand -> Bool in
                guard stand.task === box else { return false }
                stand.task = nil
                return true
            }
            // Import läuft weiter (siehe Typ-Doku); nur die Hintergrund-Laufzeit endet.
            box.task.setTaskCompleted(success: false)
            Self.logger.notice("Hintergrund-Auftrag abgelaufen, aktuell \(warAktuell, privacy: .public)")
        }
        // Ein M3U-Import, der schon vor dem Anhängen an der Schranke parkte, darf jetzt weiter.
        PlaylistTransferService.shared.backgroundCarrierDidActivate()
        publish()
    }

    /// Schreibt Titel, Untertitel und Fortschritt in den laufenden Auftrag.
    private func publish() {
        let ausgabe = state.withLock { stand -> (box: TaskBox, stand: State)? in
            guard let box = stand.task, stand.progress != nil else { return nil }
            return (box, stand)
        }
        guard let ausgabe, let progress = ausgabe.stand.progress else { return }
        let task = ausgabe.box.task
        task.progress.totalUnitCount = progress.totalUnits
        task.progress.completedUnitCount = progress.completedUnits
        task.updateTitle(
            Self.title(for: ausgabe.stand.startKind),
            subtitle: Self.subtitle(progress, sourceKind: ausgabe.stand.sourceKind)
        )
    }

    private func clearIfCurrent(_ identifier: String) {
        state.withLock { stand in
            if stand.identifier == identifier { stand = State() }
        }
    }

    // MARK: - Texte (nie mit Quellennamen, Entscheid E4)

    private static func title(for kind: BackgroundImportStartKind) -> String {
        switch kind {
        case .firstImport: String(localized: "Quelle wird importiert")
        case .refresh: String(localized: "Quelle wird aktualisiert")
        }
    }

    private static func subtitle(_ progress: BackgroundImportProgress, sourceKind: SourceKind) -> String {
        guard let stage = progress.currentStage else { return String(localized: "Wird vorbereitet …") }
        // Einsetzungen als Zeichenketten (`.formatted()`, `String(…)`), sonst entstünde ein
        // Zahl-Schlüssel ohne Übersetzung — dieselbe Regel prüft `check-localizations.sh`.
        let bereich = stage.titleText(kind: sourceKind)
        if progress.isQueue {
            return String(localized: """
                Quelle \(progress.sourceIndex.formatted()) von \(progress.sourceCount.formatted()) · \
                Schritt \(progress.stepNumber.formatted()) von \(progress.totalSteps.formatted()) · \(String(bereich))
                """)
        }
        return String(localized: "Schritt \(progress.stepNumber.formatted()) von \(progress.totalSteps.formatted()) · \(String(bereich))")
    }
}
