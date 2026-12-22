import Foundation
import IPTVSync
import IPTVDownloads

/// **Der Rückweg aus einem beendeten Download-Lauf** (B-719).
///
/// Ein Lauf endet nicht nur regulär: Er endet auch am erschöpften Schreibpfad und — seit B-719 —
/// am gescheiterten Startabgleich. Danach baut der Dienst erst beim nächsten Anlass neu auf, und
/// die kommen alle von außen: eine Nutzerabsicht, die App-Aktivierung, eine
/// Hintergrund-Vollzugsmeldung. Genau die kann es über Stunden nicht geben, während eingereihte
/// Downloads stillstehen. Ein später Anstoß von hier deckt diese Lücke.
///
/// **Der Deckel ist der Kern, nicht die Frist.** Gegen eine dauerhaft unlesbare Ablage rennt jeder
/// Wiederanlauf vergeblich an; ohne Obergrenze wäre das ein Dauerfeuer aus Startabgleichen, das
/// ausgerechnet dann Strom kostet, wenn ohnehin nichts geht. Deshalb zählt der Dienst mit und hört
/// nach drei eigenen Versuchen auf — bis die App wieder in den Vordergrund kommt und damit ein
/// echter Anlass vorliegt (`setAppActive`).
/// Was eine geänderte App-Lage auslöst — in einem Wert, damit die Sperre nur einmal genommen wird
/// und der Aufbau ausdrücklich **außerhalb** von ihr passiert.
struct DownloadActivation {
    let coordinator: DownloadCoordinator?
    let activity: DownloadAppActivity
    /// Die App ist aktiv geworden, es liefen zuvor unaufgeforderte Anläufe und es gibt gerade
    /// keinen Lauf: Dann ist dieser Vordergrundwechsel der Anlass, der den Aufbau anstößt.
    let resumesExhaustedPipeline: Bool
}

extension DownloadService {
    static let unpromptedRestartDelay: Duration = .seconds(30)
    static let maxUnpromptedRestarts = 3

    /// Räumt den Merker des beendeten Laufs und stellt — gedeckelt — einen späten Wiederanlauf.
    ///
    /// Nicht mehr `private`, seit der Wiederanlauf in einer eigenen Datei liegt: Swift bindet
    /// `private` an die DATEI, nicht an den Typ. Die Sichtbarkeit endet weiterhin am Modul.
    func pipelineStopped(runID: UUID, outcome: DownloadRunOutcome) {
        let schedulesRestart = state.withLock { state -> Bool in
            guard state.pipeline?.runID == runID else { return false }
            state.pipeline = nil
            // Der Ausgang gehört dem Lauf, dessen Merker hier fällt — ein überholter Rückruf darf
            // ihn nicht überschreiben.
            state.lastRunOutcome = outcome
            // Ein schon wartender Wiederanlauf genügt; ein zweiter würde nur denselben Aufbau
            // doppelt anstoßen.
            guard state.restartTask == nil,
                  state.unpromptedRestarts < Self.maxUnpromptedRestarts else { return false }
            state.unpromptedRestarts += 1
            return true
        }
        guard schedulesRestart else { return }
        let task = Task { [weak self] in
            try? await Task.sleep(for: Self.unpromptedRestartDelay)
            guard !Task.isCancelled, let self else { return }
            state.withLock { $0.restartTask = nil }
            // Kein zweiter Aufbau, wenn inzwischen ein echter Anlass übernommen hat:
            // `ensureStarted` baut nur bei freiem Merker.
            //
            // B-897: Dieser Pfad läuft nach einem beendeten Lauf, dessen Koordinator besteht —
            // dann lebte im Prozess schon ein Container, und ein jetzt laufender Reset stammt
            // aus diesem Prozess (`ActivityQuiesce` trägt). Ein Erstaufbau fragt ohnehin das
            // Reset-Tor im Ladehelfer.
            ensureStarted()
        }
        // Genau ein Wecker zu jeder Zeit — ein überholter wird abbestellt statt vergessen.
        let previous = state.withLock { state -> Task<Void, Never>? in
            let previous = state.restartTask
            state.restartTask = task
            return previous
        }
        previous?.cancel()
    }
}
