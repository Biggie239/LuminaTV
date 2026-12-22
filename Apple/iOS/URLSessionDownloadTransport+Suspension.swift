import Foundation
import IPTVModels
import os
import IPTVDownloads

/// **Zurückstellung und Fortsetzungsblock des Transports (B-859).**
///
/// Eigener Dateischnitt: `URLSessionDownloadTransport.swift` liefe mit ihnen über die
/// 600-Zeilen-Grenze. Der Zustand (`state`, `State`) und die kleinen Helfer (`session(for:)`,
/// `yield`, `attemptID(of:)`) sind deshalb modulintern statt `private` — Swift bindet `private`
/// an die Datei. Die Sichtbarkeit endet am Modul.
///
/// **Der Fortsetzungsblock trägt die Adresse samt Zugangsdaten** (ADR 0002, Ergänzung vom
/// 2026-11-02): Er lebt ausschließlich im Prozessspeicher, gebunden an die Versuchskennung, und
/// entsteht an genau einer Stelle — `suspendTask`.
extension URLSessionDownloadTransport {

    /// Wo eine selbst angeforderte Zurückstellung gerade steht (B-859).
    enum SuspensionStage {
        /// Angefordert; weder der Block noch der Rückruf sind eingetroffen.
        case requested
        /// Der Block ist (oder bleibt) abgelegt; der Rückruf steht aus.
        case blockProduced
        /// Der Rückruf ist eingetroffen; der Block steht aus.
        case callbackReceived
    }

    func suspend(attemptID: UUID) async {
        for pool in DownloadSessionPool.allCases {
            guard let session = session(for: pool) else { continue }
            for task in await session.allTasks where self.attemptID(of: task) == attemptID {
                if let downloadTask = task as? URLSessionDownloadTask {
                    suspendTask(downloadTask, attemptID: attemptID)
                }
            }
        }
    }

    func discardResumeData(attemptID: UUID) async {
        _ = state.withLock { $0.resumeData.removeValue(forKey: attemptID) }
    }

    /// **Die einzige Stelle, an der ein Fortsetzungsblock entsteht** (ADR 0002, Addendum zu B-859).
    ///
    /// Erst die Vormerkung, dann der Abbruch: Der Rückruf `didCompleteWithError` erkennt an ihr,
    /// dass der Abbruch von uns stammt. Der Block geht unter dem Schloss in den Speicher — nie auf
    /// Platte, nie ins Protokoll. Die Rückmeldungen (Block, Rückruf) kommen ungeordnet; wer als
    /// zweiter eintrifft, meldet (`finishSuspension`).
    private func suspendTask(_ task: URLSessionDownloadTask, attemptID: UUID) {
        state.withLock { $0.suspensions[attemptID] = .requested }
        task.cancel(byProducingResumeData: { [weak self] data in
            guard let self else { return }
            let report = self.state.withLock { state -> Bool in
                // Ein Nutzerabbruch hat die vorgemerkte Zurückstellung inzwischen gestrichen: Dann
                // gehört dieser Block niemandem mehr und wird nicht abgelegt.
                guard state.suspensions[attemptID] != nil else { return false }
                if let data { state.resumeData[attemptID] = data }
                switch state.suspensions[attemptID] {
                case .callbackReceived:
                    state.suspensions.removeValue(forKey: attemptID)
                    return true
                case .requested:
                    state.suspensions[attemptID] = .blockProduced
                    return false
                case .blockProduced, nil:
                    return false
                }
            }
            if report { self.reportSuspension(attemptID: attemptID) }
        })
    }

    /// Meldet `taskSuspended`; ob ein Block vorliegt, liest sie erst jetzt, wo beides da ist.
    private func reportSuspension(attemptID: UUID) {
        let resumable = state.withLock { $0.resumeData[attemptID] != nil }
        yield(.taskSuspended(attemptID: attemptID, resumable: resumable))
    }

    /// Wie `cancelIfWithoutBytes`, aber als Zurückstellung mit Fortsetzungsblock (B-859): Lesen des
    /// Byte-Stands, Vormerkung und Abbruch im selben Block auf der Delegate-Reihe, unter der
    /// Erlaubnis des Koordinators.
    func suspendIfWithoutBytes(
        attemptID: UUID, beyond baseline: Int64, permit: DownloadCancellationPermit?
    ) async -> DownloadCancellationOutcome {
        for pool in DownloadSessionPool.allCases {
            guard let session = session(for: pool) else { continue }
            let outcome: DownloadCancellationOutcome? = await withCheckedContinuation { continuation in
                session.getAllTasks { tasks in
                    guard let task = tasks.first(where: { self.attemptID(of: $0) == attemptID }),
                          let downloadTask = task as? URLSessionDownloadTask else {
                        continuation.resume(returning: nil)
                        return
                    }
                    guard task.countOfBytesReceived > baseline else {
                        let suspended: Bool
                        if let permit {
                            suspended = permit.cancelIfValid {
                                self.suspendTask(downloadTask, attemptID: attemptID)
                            }
                        } else {
                            self.suspendTask(downloadTask, attemptID: attemptID)
                            suspended = true
                        }
                        continuation.resume(returning: suspended ? .cancelled : .noLongerWanted)
                        return
                    }
                    continuation.resume(returning: .bytesArrived)
                }
            }
            if let outcome { return outcome }
        }
        return .noTask
    }

    /// Zurückstellung **unter einer Startfreigabe** (B-907 PR 3b): Auftragssuche, Prüfung und
    /// Abbruch im selben Block auf der Delegate-Reihe, der Abbruch atomar in `performIfValid`.
    ///
    /// **Der Abbruch ist die unumkehrbare Wirkung** — wer ihn nach einem Widerruf noch ausspräche,
    /// beendete einen Transfer, den niemand mehr pausieren will. Die Freigabe hat Vorrang vor `state`
    /// (Sperrvertrag L1): `suspendTask` nimmt `state` innerhalb des Körpers, nie umgekehrt. Der
    /// Körper ist kurz und synchron (L2).
    func suspendIfPermitted(
        attemptID: UUID, permit: PlaybackStartPermit
    ) async -> DownloadCancellationOutcome {
        for pool in DownloadSessionPool.allCases {
            guard let session = session(for: pool) else { continue }
            let outcome: DownloadCancellationOutcome? = await withCheckedContinuation { continuation in
                session.getAllTasks { tasks in
                    guard let task = tasks.first(where: { self.attemptID(of: $0) == attemptID }),
                          let downloadTask = task as? URLSessionDownloadTask else {
                        continuation.resume(returning: nil)
                        return
                    }
                    let suspended = permit.performIfValid {
                        self.suspendTask(downloadTask, attemptID: attemptID)
                    }
                    continuation.resume(returning: suspended ? .cancelled : .noLongerWanted)
                }
            }
            if let outcome { return outcome }
        }
        return .noTask
    }

    /// Der Rückruf einer selbst angeforderten Zurückstellung ist da. Meldet, wenn der Block schon
    /// abgelegt ist; sonst vermerkt er sich und überlässt die Meldung dem Abschluss der
    /// Abbruchanfrage (`suspendTask`).
    func noteCallbackOfSuspension(attemptID: UUID, errorResumeData: Data?) {
        let report = state.withLock { state -> Bool in
            // Hat der Fehler den Block selbst mitgebracht, genügt das.
            if let errorResumeData, state.resumeData[attemptID] == nil {
                state.resumeData[attemptID] = errorResumeData
            }
            switch state.suspensions[attemptID] {
            case .blockProduced:
                state.suspensions.removeValue(forKey: attemptID)
                return true
            case .requested:
                state.suspensions[attemptID] = .callbackReceived
                return false
            case .callbackReceived, nil:
                return false
            }
        }
        if report { reportSuspension(attemptID: attemptID) }
    }
}
