import Foundation
import IPTVSync

/// Die Systemrückrufe der Playlist-Sitzung (B-744, PR 2).
///
/// **Sie entscheiden nichts.** Ob eine Antwort brauchbar ist, welcher Code aus einem Fehler wird
/// und wie die Datei heißt, steht im Paket; hier wird nur übersetzt und zugestellt. Das ist keine
/// Stilfrage: Dieses Target hat kein Test-Target, jede Regel an dieser Stelle wäre nur am Gerät
/// prüfbar.
extension PlaylistTransferService {

    /// **Die Übernahme muss synchron passieren.** Apples Zusage endet mit der Rückkehr aus diesem
    /// Rückruf — danach ist die Systemdatei weg. Ein `await` dazwischen hätte sie verloren
    /// (dieselbe Falle wie im Download-Transport).
    func urlSession(
        _ session: URLSession, downloadTask: URLSessionDownloadTask,
        didFinishDownloadingTo location: URL
    ) {
        // **Die Zuordnung darf nicht am Speicher hängen**. Nach einem
        // Prozess-Tod ist die Wartenden-Tabelle leer — und genau dann weckt iOS die App auf, um
        // die fertige Datei zu übergeben. Wer hier auf einen Wartenden besteht, verwirft die
        // Playlist im einzigen Fall, für den es das Aufwecken überhaupt gibt. Die dauerhafte
        // Zuordnung steht in der Auftragsbeschreibung; sie wird deshalb zuerst gelesen und der
        // lebende Wartende nur noch zusätzlich bedient.
        guard let zuordnung = PlaylistTaskMetadata.parse(downloadTask.taskDescription) else {
            // Kein bestimmbares Ziel — ein herrenloser Auftrag aus einem früheren Build. Nichts
            // übernehmen, nichts raten, abbrechen.
            logger.error("Auftrag ohne lesbare Zuordnung verworfen")
            downloadTask.cancel()
            return
        }

        guard let antwort = downloadTask.response as? HTTPURLResponse else {
            // Keine HTTP-Antwort heißt: nichts, worauf sich ein Urteil stützen ließe.
            beende(downloadTask.taskIdentifier, mit: .failure(PlaylistTransferError(code: .badServerResponse)))
            return
        }
        if let absage = PlaylistTransferAssessment.verdict(statusCode: antwort.statusCode) {
            // Eine Fehlerseite ist keine Playlist. Sie stillschweigend als Katalog einzulesen wäre
            // schlimmer als ein ehrlicher Fehlschlag. Das System räumt die Temp-Datei selbst weg.
            beende(downloadTask.taskIdentifier, mit: .failure(absage))
            return
        }

        // **Entscheidung und Ablage in EINEM Schritt**.
        // Die Epoche vorher zu erfragen und danach abzulegen war ein Prüf-dann-handle-Rennen:
        // Dazwischen passte ein vollständiges Zurücksetzen, und der bereits freigegebene Rückruf
        // schrieb die Playlist zurück. Der Koordinator hält beides unter derselben Sperre.
        //
        // Dass die Übernahme seit dem vorletzten Fund nicht mehr an einem lebenden Wartenden
        // hängt, hat dieses Fenster überhaupt erst geöffnet — die Prüfung ist der Preis dafür.
        let epoche = zustand.withLock { $0.wartende[downloadTask.taskIdentifier]?.epoche }
        switch ablage.stageIfCurrent(
            from: location, sourceID: zuordnung.sourceID,
            playlistDigest: zuordnung.playlistDigest, taskEpoch: epoche
        ) {
        case .staged:
            // **Den Beobachter wecken**. Ohne diese Meldung verpasst die
            // Wiederaufnahme den Fall „Quellen längst geladen, Datei kommt danach" — die
            // Quellenliste ändert sich dabei nicht, und niemand sähe je wieder nach.
            //
            // Ein loser `Task` ist hier richtig und nicht bequem: Der Rückruf läuft auf der
            // Delegate-Reihe, SwiftUI beobachtet nur auf dem MainActor, und die Meldung darf die
            // synchrone Übernahme nicht aufhalten. Sie trägt keinen Zustand, nur ein „es hat sich
            // etwas geändert" — geht sie verloren, geht kein Datum verloren.
            let stand = ablage.stageGeneration
            Task { @MainActor in PlaylistStagingSignal.shared.update(to: stand) }
        case .discarded:
            logger.info("Auftrag gehoert nicht mehr zum Bestand — nichts abgelegt")
            beende(downloadTask.taskIdentifier, mit: .failure(CancellationError()))
            return
        case .failed:
            // Bandbreite bezahlt, Datei verloren — und die Ursache liegt am Gerät. Ehrlich
            // gemeldet statt als Netzfehler getarnt (Nutzerentscheid 2026-08-27).
            logger.error("Playlist nicht ablegbar für Quelle \(zuordnung.sourceID, privacy: .public)")
            beende(
                downloadTask.taskIdentifier,
                mit: .failure(PlaylistTransferError(reason: .storageUnavailable))
            )
            return
        }

        guard let abgelegt = ablage.usableFile(
            sourceID: zuordnung.sourceID, playlistDigest: zuordnung.playlistDigest, now: Date()
        ) else {
            // Abgelegt, aber sofort nicht mehr gültig — praktisch nur bei einer Uhr, die während
            // der Übertragung gesprungen ist. Kein Netzfehler, also auch keine Netzmeldung.
            beende(
                downloadTask.taskIdentifier,
                mit: .failure(PlaylistTransferError(reason: .storageUnavailable))
            )
            return
        }
        beende(downloadTask.taskIdentifier, mit: .success(abgelegt))
    }

    func urlSession(
        _ session: URLSession, task: URLSessionTask, didCompleteWithError error: (any Error)?
    ) {
        guard let wartender = zustand.withLock({ $0.wartende[task.taskIdentifier] }) else {
            // Kein Wartender: Entweder hat der Erfolgsweg ihn bereits abgeschlossen, oder der
            // Prozess war zwischendurch weg. Beides braucht hier nichts mehr — die Datei wurde im
            // Rückruf darüber übernommen, und ein zweites `resume` derselben Fortsetzung wäre ein
            // Absturz. Ein Fehler ohne Wartenden bleibt bewusst still: Er gehört zu einem Lauf,
            // den niemand mehr verfolgt.
            return
        }
        guard let error else {
            // Ohne Fehler und ohne vorherigen Erfolg gibt es keine Datei. Nichts zu melden wäre
            // ein für immer wartender Aufrufer.
            beende(task.taskIdentifier, mit: .failure(PlaylistTransferError(code: nil)))
            return
        }
        // **Geprüft wird die Absicht, nicht der Fehlercode.** Auch eine Gegenstelle kann eine
        // Verbindung abbrechen; das bleibt ein echter Netzwerkfehler und muss einer bleiben
        // (Vertrag aus B-612 PR 3).
        if wartender.marke.wurdeAbgebrochen, (error as? URLError)?.code == .cancelled {
            beende(task.taskIdentifier, mit: .failure(CancellationError()))
            return
        }
        beende(
            task.taskIdentifier,
            mit: .failure(PlaylistTransferError(code: PlaylistTransferAssessment.failureCode(for: error)))
        )
    }

    /// **Erst hier wird quittiert.** Die Meldung steht garantiert hinter allen Rückrufen ihrer
    /// Sitzung — die Reihe ist seriell. Früher zu quittieren beendete die Zustellung mitten im
    /// Lauf; das System hielte die App für fertig, obwohl sie es nicht ist.
    ///
    /// Anders als beim Download folgt hier kein Datenbankschreiben mehr: Die Übernahme lag
    /// synchron im Rückruf davor. Deshalb ist dieser Punkt wirklich das Ende der Arbeit, die das
    /// Hintergrundfenster leisten muss.
    func urlSessionDidFinishEvents(forBackgroundURLSession session: URLSession) {
        let quittung = zustand.withLock { stand -> (@Sendable () -> Void)? in
            let handler = stand.quittung
            stand.quittung = nil
            return handler
        }
        quittung?()
    }

    /// Schließt genau einen Wartenden ab — **genau einmal**.
    ///
    /// Das Entfernen und das Fortsetzen liegen zusammen: Wer den Eintrag entfernt hat, besitzt die
    /// Fortsetzung. Zwei Rückrufe zum selben Auftrag (Erfolg und Abschluss) können sich damit
    /// nicht gegenseitig überholen, und ein doppeltes `resume` — ein Absturz — ist ausgeschlossen.
    private func beende(_ taskIdentifier: Int, mit ergebnis: Result<URL, any Error>) {
        let wartender = zustand.withLock { $0.wartende.removeValue(forKey: taskIdentifier) }
        guard let wartender else { return }
        wartender.fortsetzung.resume(with: ergebnis)
    }
}
