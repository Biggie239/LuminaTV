import Foundation
import IPTVSync
import os

extension PlaylistTransferService: PlaylistFileTransferring {

    // MARK: - Der Abruf

    func fetchPlaylistFile(sourceID: UUID, url: URL, playlistDigest: String) async throws -> URL {
        räumeAbgelaufeneEinmal()

        if let vorhanden = ablage.usableFile(
            sourceID: sourceID, playlistDigest: playlistDigest, now: Date()
        ) {
            // Wiederaufnahme ohne Netz: Die Übertragung war fertig, nur die Verarbeitung nicht.
            logger.info("Playlist aus der Ablage übernommen für Quelle \(sourceID, privacy: .public)")
            try await warteAufVordergrund()
            return vorhanden
        }

        let datei = try await übertrage(sourceID: sourceID, url: url, playlistDigest: playlistDigest)
        // **Die Vordergrund-Schranke, und sie ist der Kern des Nutzerentscheids.** Das
        // Hintergrundfenster leistet ausschließlich die Dateiübernahme; Parsen und Wegschreiben
        // von 50.000 Einträgen passen dort nicht sicher hinein. Kommt die Datei an, während die
        // App schläft, parkt der Aufrufer hier, bis der Nutzer die App wieder öffnet — es sei denn,
        // ein vom Nutzer gestarteter Import hält einen Hintergrund-Auftrag (B-894, ADR 0011).
        try await warteAufVordergrund()
        return datei
    }

    private func übertrage(sourceID: UUID, url: URL, playlistDigest: String) async throws -> URL {
        guard let sitzung = zustand.withLock({ $0.sitzung }) else {
            throw PlaylistTransferError(code: nil)
        }
        let marke = Abbruchmarke()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { fortsetzung in
                let auftrag = sitzung.downloadTask(with: URLRequest(url: url))
                // Vor `resume`: Ohne Kennung wäre der Auftrag nach einem Prozessneustart nicht
                // mehr zuzuordnen. Quelle und Abdruck, nie die Adresse (ADR 0002). Schreiben und
                // Lesen benutzen **denselben** Typ — zwei Formate wären zwei Gelegenheiten,
                // auseinanderzulaufen, und der Leser sitzt im Kaltstart ohne jede Absicherung.
                auftrag.taskDescription = PlaylistTaskMetadata(
                    sourceID: sourceID, playlistDigest: playlistDigest
                ).taskDescription
                guard marke.binden(auftrag) else {
                    fortsetzung.resume(throwing: CancellationError())
                    return
                }
                zustand.withLock { stand in
                    stand.wartende[auftrag.taskIdentifier] = Wartender(
                        sourceID: sourceID, playlistDigest: playlistDigest,
                        marke: marke, epoche: ablage.currentEpoch, fortsetzung: fortsetzung
                    )
                }
                auftrag.resume()
            }
        } onCancel: {
            marke.abbrechen()
        }
    }

    /// Parkt, solange die App im Hintergrund ist. Abbrechbar — sonst hinge ein Zurücksetzen
    /// (`cancelInFlightWork`, B-738) für immer an einer App, die niemand mehr öffnet.
    private func warteAufVordergrund() async throws {
        let schlüssel = UUID()
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { fortsetzung in
                let sofort = zustand.withLock { stand -> Bool in
                    // Die Lage wird **unter derselben Sperre** geprüft, unter der sich eingetragen
                    // wird. Getrennt gelesen könnte der Vordergrund genau dazwischen eintreten,
                    // und der Aufrufer parkte bis zum nächsten Wechsel.
                    // B-894 (ADR 0011): Ein aktiver Hintergrund-Auftrag öffnet die Schranke auch
                    // ohne Vordergrund; ohne ihn gilt B-744-Invariante 4 unverändert.
                    let offen = StagedPlaylistGate.mayProcess(
                        inForeground: stand.imVordergrund,
                        carrierActive: ImportBackgroundRuntime.shared.isCarrierActive
                    )
                    guard !offen else { return true }
                    stand.anDerSchranke[schlüssel] = fortsetzung
                    return false
                }
                if sofort { fortsetzung.resume() }
            }
        } onCancel: {
            let fortsetzung = zustand.withLock { $0.anDerSchranke.removeValue(forKey: schlüssel) }
            fortsetzung?.resume(throwing: CancellationError())
        }
    }

    // MARK: - Aufräumen

    func discardPlaylistFile(sourceID: UUID) async {
        // Best effort: Eine nicht löschbare Datei ist ärgerlich, aber kein Grund, einen geglückten
        // Import als Fehlschlag zu melden. Der Sweep holt sie später.
        ablage.discard(sourceID: sourceID)
    }

    func cancelAll() async {
        // **Die Epoche springt VOR dem ersten `await`**. Zwischen dem
        // Abbrechen der Aufträge und dem Löschen der Ablage liegen Wartepunkte; ein Transfer, der
        // vorher fertig geworden ist, kann seinen Erfolgsrückruf in genau dieser Zeit zugestellt
        // bekommen. Ab hier legt er nichts mehr ab.
        ablage.beginReset()

        guard let sitzung = zustand.withLock({ $0.sitzung }) else {
            ablage.finishReset()
            return
        }
        for auftrag in await sitzung.allTasks {
            auftrag.cancel()
        }
        if !ablage.finishReset() {
            logger.error("Ablage beim Zurücksetzen nicht vollständig geräumt")
        }
    }

    /// Einmal je Prozess, beim ersten Abruf: Was zeitlich nicht mehr gilt, fliegt raus.
    ///
    /// **Bewusst nur die Zeit, nicht die Verwaistheit.** Wer verwaiste Dateien erkennen will, muss
    /// die lebenden Quellen kennen — die liegen in SwiftData, und dieser Dienst kennt sie nicht.
    /// Der Weg dorthin gehört zum Reset-Pfad und kommt mit dem nächsten Schritt.
    private func räumeAbgelaufeneEinmal() {
        let fällig = zustand.withLock { stand -> Bool in
            guard !stand.geräumt else { return false }
            stand.geräumt = true
            return true
        }
        guard fällig else { return }
        ablage.sweepExpired(now: Date())
    }
}
