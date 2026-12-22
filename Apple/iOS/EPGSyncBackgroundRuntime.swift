import BackgroundTasks
import Foundation
import IPTVSync
import os
import Synchronization

/// **Systemauftrag für „Jetzt synchronisieren“ (B-905 PR 9, Plan §26).** Dünner Adapter auf `BGTaskScheduler`, gebaut nach
/// `ImportBackgroundRuntime` (B-894, ADR 0011): Ein `BGContinuedProcessingTask` hält einen per Knopf gestarteten EPG-Abruf am
/// Leben, wenn die App in den Hintergrund geht. Das System zeigt Titel, Untertitel und Fortschritt selbst; die Fläche gehört Apple.
///
/// **Die Entscheidungen liegen im Paket** (`EPGSyncCarrier`, `EPGBackgroundCarriage`): wann angemeldet wird, wann der Auftrag
/// angenommen oder abgeschlossen wird und was bei Ablauf geschieht. Dieser Adapter spricht nur mit dem System:
/// - **Frische UUID je Anmeldung**, `register` vor `submit`, `strategy = .fail`: Sofort oder gar nicht, wie bei B-894.
/// - **Der Start-Handler fragt den Träger** (`systemDidStart`): Kommt der Auftrag zu spät (Arbeit schon beendet, App im
///   Hintergrund ohne Träger, fremde Kennung), wird er sofort abgeschlossen.
/// - **Ablauf heißt hier Abbruch** (Nutzerentscheid N9-1, anders als beim Import): Der Träger hebt die Epochen synchron an und
///   beendet die Läufe ohne Fehlerwort; erst danach wird der Auftrag abgeschlossen.
/// - **Abschluss genau einmal:** Wer den Auftragskasten unter der Sperre entnimmt, schließt ab.
///
/// Dieser Auftrag öffnet nie die Vordergrund-Schranke des Playlist-Imports (B-744): Er ist kein `ImportBackgroundRuntime`
/// und hängt nicht an `isCarrierActive`.
final class EPGSyncBackgroundRuntime: Sendable {
    static let shared = EPGSyncBackgroundRuntime()

    private static let logger = Logger(subsystem: "de.lokalwerk.iptv", category: "EPG.Background")

    /// Der Systemauftrag ist nicht `Sendable`. Zugriffe laufen nur über die Sperre; `updateTitle`, `progress` und
    /// `setTaskCompleted` sind laut Apple threadsicher.
    private final class TaskBox: @unchecked Sendable {
        let task: BGContinuedProcessingTask
        init(_ task: BGContinuedProcessingTask) { self.task = task }
    }

    /// Die vom System gestarteten Aufträge nach Kennung. Jede Kennung gilt für genau eine Anmeldung.
    private let boxes = Mutex<[String: TaskBox]>([:])

    /// Setzt die Systemzugriffe des gemeinsamen Trägers (einmal beim Start der App).
    func install() {
        EPGSyncCarrier.shared.install(EPGSyncCarrier.Hooks(
            submit: { [self] id in submit(identifier: id) },
            complete: { [self] id, success in complete(id: id, success: success) },
            publish: { [self] id, display in publish(id: id, display: display) },
            raiseEpochs: { ending in EPGCoordinatorEntry.markBackground(ending: ending) },
            // Die Epochen stehen schon (`raiseEpochs`); die Schwellen im Zustand genügen, es folgt nur der Abbruch.
            notifyBackground: { _ in await EPGCoordinatorEntry.applyBackgroundFloors() }
        ))
    }

    // MARK: - Systemauftrag

    private func submit(identifier: String) -> Bool {
        // Jede Kennung wird genau einmal angemeldet — Apple beendet die App bei einer zweiten Anmeldung derselben Kennung.
        let registered = BGTaskScheduler.shared.register(forTaskWithIdentifier: identifier, using: nil) { [self] task in
            attach(task, identifier: identifier)
        }
        guard registered else {
            Self.logger.error("EPG-Auftrag nicht angemeldet (Kennung nicht erlaubt)")
            return false
        }
        let request = BGContinuedProcessingTaskRequest(
            identifier: identifier,
            title: Self.title,
            subtitle: String(localized: "Wird vorbereitet …")
        )
        // Sofort oder gar nicht: Ein später nachgereichter Auftrag würde einen Abruf anzeigen, der längst fertig ist.
        request.strategy = .fail
        do {
            try BGTaskScheduler.shared.submit(request)
            return true
        } catch {
            // Kein Fehler für den Nutzer: Der Abruf läuft wie vor B-905 PR 9 im Vordergrund weiter.
            // Typisch im Simulator („not available on this platform") und ohne Nutzeraktion.
            Self.logger.notice("EPG-Auftrag nicht verfügbar: \(String(describing: error), privacy: .public)")
            return false
        }
    }

    private func attach(_ task: BGTask, identifier: String) {
        guard let task = task as? BGContinuedProcessingTask else {
            task.setTaskCompleted(success: false)
            return
        }
        boxes.withLock { $0[identifier] = TaskBox(task) }
        // Apple empfiehlt, den Ablauf-Handler als Erstes zu setzen: Läuft der Auftrag schon vor der Annahme ab,
        // gibt es sonst keinen Handler. Ein veralteter Handler wirkt nicht — der Träger vergleicht die Kennung; Abschluss
        // und Abbruch folgen dort, der Abschluss wirkt über die Entnahme aus `boxes` genau einmal.
        task.expirationHandler = {
            EPGSyncCarrier.shared.systemDidExpire(id: identifier)
        }
        // Die Entscheidung trifft der Träger unter seiner Sperre: Kennung aktuell, Vordergrund, mindestens ein Schein offen.
        guard EPGSyncCarrier.shared.systemDidStart(id: identifier) else {
            // Der Abruf war schon zu Ende oder die App längst im Hintergrund: kein Zustand, sofort abschließen.
            complete(id: identifier, success: true)
            return
        }
    }

    /// Schließt den Auftrag genau einmal ab; für eine unbekannte oder schon abgeschlossene Kennung ein Nichts.
    private func complete(id: String, success: Bool) {
        guard let box = boxes.withLock({ $0.removeValue(forKey: id) }) else { return }
        let task = box.task
        if success { task.progress.completedUnitCount = task.progress.totalUnitCount }
        task.setTaskCompleted(success: success)
        Self.logger.notice("EPG-Auftrag beendet, Erfolg \(success, privacy: .public)")
    }

    /// Schreibt Titel, Untertitel und Fortschritt in den laufenden Auftrag. Der Wert fällt nie (Apple beendet Aufträge mit
    /// stehendem Fortschritt bevorzugt, ein fallender Ring wäre unehrlich).
    private func publish(id: String, display: EPGSyncCarrier.Display) {
        // Lesen, Vergleichen und Schreiben unter einer Sperre: Zwei gleichzeitige Meldungen (Start-Handler und Aktor) können
        // keinen kleineren Stand zuletzt schreiben.
        let box = boxes.withLock { table -> TaskBox? in
            guard let box = table[id] else { return nil }
            let progress = box.task.progress
            progress.totalUnitCount = display.totalUnits
            if display.completedUnits > progress.completedUnitCount {
                progress.completedUnitCount = display.completedUnits
            }
            return box
        }
        box?.task.updateTitle(Self.title, subtitle: Self.subtitle(programmes: display.programmes))
    }

    // MARK: - Texte (nie mit Quellennamen, wie E4 bei B-894)

    private static var title: String { String(localized: "TV-Programm wird aktualisiert") }

    private static func subtitle(programmes: Int) -> String {
        guard programmes > 0 else { return String(localized: "Wird vorbereitet …") }
        // Als Zeichenkette eingesetzt (`.formatted()`), sonst entstünde ein Zahl-Schlüssel ohne Übersetzung (check-localizations.sh).
        return String(localized: "\(programmes.formatted()) Sendungen geladen")
    }
}
