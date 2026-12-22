import Foundation
import IPTVDownloads

extension DownloadService {
    /// B-728: Hält die System-Hintergrund-Sitzungen an, bevor der Reset die Downloads-Wurzel
    /// löscht — den laufenden Transfer bricht `DownloadCoordinator.cancelInFlightWork()` als
    /// Teilnehmer bereits ab, die beiden `URLSession`-Sitzungen selbst leistet das nicht.
    ///
    /// Bewusst KEIN `invalidateAndCancel`: Der Dienst muss nach einem abgebrochenen Reset
    /// (Aufgeben, Absturz) weiterleben können — ein ungültig gemachter Transport ließe sich nie
    /// wieder verwenden (Backlog-Lehre „ein Abbruch legt den Download-Koordinator nicht lahm").
    ///
    /// **B-897: Ohne Transport wird er hier gebaut, statt nichts zu tun.** Ein beim Start
    /// fortgesetzter Reset findet keinen Transport vor — der Dienst läuft hinter dem Reset-Tor nicht
    /// an —, während das System die Aufträge der vorigen Sitzung weiterlädt. Abbrechen lassen sie
    /// sich nur über eine Sitzung mit derselben Kennung, und davon darf es je Prozess genau eine
    /// geben; deshalb entsteht hier derselbe Transport, den ein späterer Aufbau übernimmt
    /// (`prepareTransport`). Gebaut unter der Sperre, damit kein zweiter neben ihm entsteht.
    func cancelAllBackgroundTransfers() async {
        let transport = state.withLock { state -> URLSessionDownloadTransport in
            if let existing = state.transport { return existing }
            let created = URLSessionDownloadTransport(
                fileStore: DownloadFileStore(root: Self.downloadsRoot)
            )
            state.transport = created
            return created
        }
        await transport.cancelAllLegacyTasks()
    }
}
