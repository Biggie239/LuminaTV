import Foundation
import SwiftData
import IPTVModels

extension DownloadRegistry {
    func snapshot(_ download: OfflineDownload) throws -> DownloadSnapshot {
        let allAttempts = attempts(of: download)
        guard let current = allAttempts.first(where: {
            $0.attemptID == download.currentAttemptID
        }) else { throw DownloadRegistryError.invalidCurrentAttempt }
        return DownloadSnapshot(download, currentAttempt: current, attempts: allAttempts)
    }

    func snapshotIfPossible(_ download: OfflineDownload) throws -> DownloadSnapshot? {
        guard download.currentAttemptID != nil else { return nil }
        return try snapshot(download)
    }

    func validate(_ download: OfflineDownload) throws {
        let matches = attempts(of: download).filter {
            $0.attemptID == download.currentAttemptID && $0.downloadID == download.id
        }
        guard matches.count == 1 else { throw DownloadRegistryError.invalidCurrentAttempt }
    }

    func saveUnifiedOrRollback(allowingMissingCurrentFor id: UUID? = nil) throws {
        do {
            let downloads = try modelContext.fetch(FetchDescriptor<OfflineDownload>())
            for download in downloads where download.id != id {
                try validate(download)
            }
            try modelContext.saveUnlessResetting()
        } catch {
            modelContext.rollback()
            throw error
        }
    }

    func attach(_ attempt: DownloadAttempt, to download: OfflineDownload) {
        attempt.downloadID = download.id
        attempt.download = download
        download.attempts.append(attempt)
    }

    func detachAndDelete(_ attempt: DownloadAttempt, from download: OfflineDownload) {
        download.attempts.removeAll { $0.id == attempt.id }
        attempt.download = nil
        modelContext.delete(attempt)
    }

    func attempts(of download: OfflineDownload) -> [DownloadAttempt] {
        download.attempts
    }

    func currentAttempt(of download: OfflineDownload) throws -> DownloadAttempt {
        guard let attempt = attempts(of: download).first(where: {
            $0.attemptID == download.currentAttemptID
        }) else { throw DownloadRegistryError.invalidCurrentAttempt }
        return attempt
    }

    func targetAttempt(
        for event: DownloadEvent,
        in download: OfflineDownload
    ) throws -> DownloadAttempt? {
        if let attemptID = event.attemptID {
            return attempts(of: download).first(where: { $0.attemptID == attemptID })
        }
        return try currentAttempt(of: download)
    }

    func storageFallback(
        for candidate: DownloadAttempt,
        in download: OfflineDownload
    ) -> DownloadAttempt? {
        let retained = attempts(of: download).filter { $0.id != candidate.id }
        if let fallbackID = candidate.storageFallbackAttemptID,
           let exact = retained.first(where: { $0.attemptID == fallbackID }),
           Self.canResumeAfterStorageCandidateFailure(exact.status) {
            return exact
        }
        return retained.first(where: { $0.status == .finishing })
    }

    func downloadModel(id: UUID) throws -> OfflineDownload? {
        try modelContext.fetch(FetchDescriptor<OfflineDownload>(
            predicate: #Predicate { $0.id == id }
        )).first
    }

    func attemptModel(id: UUID) throws -> DownloadAttempt? {
        try modelContext.fetch(FetchDescriptor<DownloadAttempt>(
            predicate: #Predicate { $0.attemptID == id }
        )).first
    }

    func entry(
        streamID: String,
        sourceID: UUID,
        kind: ChannelKind
    ) throws -> OfflineDownload? {
        let rawKind = kind.rawValue
        return try modelContext.fetch(FetchDescriptor<OfflineDownload>(
            predicate: #Predicate {
                $0.streamID == streamID && $0.sourceID == sourceID && $0.kindRawValue == rawKind
            }
        )).first
    }

    func ownedStagedAttemptIDs(_ download: OfflineDownload) -> Set<UUID> {
        Set(attempts(of: download).compactMap { attempt in
            !attempt.isPlaceholder
                && DownloadAttemptTransition.legalArtifacts(in: attempt.status).contains(.staged)
                ? attempt.attemptID : nil
        })
    }

    func ownedStoredFilePaths(_ download: OfflineDownload) -> Set<String> {
        Set(attempts(of: download).compactMap { attempt in
            DownloadAttemptTransition.legalArtifacts(in: attempt.status).contains(.stored)
                ? attempt.relativeFilePath : nil
        })
    }

    func occupiedSlot(in downloads: [OfflineDownload]) throws -> DownloadSlotHolder? {
        for download in downloads {
            for attempt in attempts(of: download) where Self.holdsTransferSlot(attempt.status) {
                let visible = try currentAttempt(of: download).status.visibleStatus
                return download.currentAttemptID == attempt.attemptID
                    ? .row(visible) : .retainedAttempt(visible)
            }
        }
        return nil
    }

    func queueShape(
        _ rows: [DownloadSnapshot],
        networkClass: DownloadNetworkClass,
        occupied: DownloadSlotHolder?
    ) -> DownloadQueueIdleShape {
        let queued = rows.filter { $0.status == .queued }
        return DownloadQueueIdleShape(
            queued: queued.count,
            runnable: queued.filter {
                $0.sourceID != nil && DownloadPolicy.isRunnable(
                    allowsCellular: $0.allowsCellular,
                    cellularStalled: $0.cellularStalled,
                    on: networkClass
                )
            }.count,
            occupied: occupied
        )
    }

    static func holdsTransferSlot(_ status: DownloadAttemptStatus) -> Bool {
        switch status {
        case .preparing, .downloading, .preempting, .cancelling, .removing:
            true
        case .queued, .interrupted, .awaitingEvidence, .discarding, .finishing, .suspended,
             .completed, .failed, .cancelled:
            false
        }
    }

    static func carriesSystemAttempt(_ status: DownloadAttemptStatus) -> Bool {
        switch status {
        case .preparing, .downloading, .awaitingEvidence, .preempting, .cancelling,
             .removing, .finishing:
            true
        case .queued, .interrupted, .discarding, .suspended, .completed, .failed, .cancelled:
            false
        }
    }

    /// **`finishing` ist kein Vielleicht, sondern ein Beweis** (B-699): Jede Kante nach
    /// `finishing` setzt `fileStaged` voraus, und dieses Ereignis entsteht ausschließlich, nachdem
    /// der Adapter die Datei eines beendeten Systemauftrags übernommen hat. Ein solcher Versuch hat
    /// keinen Auftrag mehr, den man abbrechen könnte — und der Transport meldet für einen nicht
    /// mehr existierenden Auftrag folgerichtig kein `taskCancelled`.
    ///
    /// Ihn hier als lebendig zu führen erzeugte deshalb eine Barriere, deren Auflösung nie eintraf:
    /// Der Versuch blieb in `cancelling`, hielt den einen Transfer-Platz für die gesamte
    /// Warteschlange und bewahrte seine Zwischenablage-Datei bis zum nächsten Kaltstart.
    static func mayStillHaveLiveTask(_ status: DownloadAttemptStatus) -> Bool {
        switch status {
        case .queued, .preparing, .downloading, .awaitingEvidence, .preempting,
             .cancelling, .removing:
            true
        case .finishing, .interrupted, .discarding, .suspended, .completed, .failed, .cancelled:
            false
        }
    }

    /// **Für diesen Versuch wird niemand mehr ein Terminalereignis liefern.**
    ///
    /// Abgeleitet aus `settlementAuthority` und nicht als zweite Liste gepflegt: Ein lebender
    /// Systemauftrag und die laufende Start-Pipeline sagen ihre Meldung zu; ein bereits
    /// verbrauchtes Terminalereignis und ein Zustand ohne Zuständigen tun das nicht.
    static func lacksSettlementAuthority(_ status: DownloadAttemptStatus) -> Bool {
        switch DownloadTransition.settlementAuthority(for: status.visibleStatus) {
        case .liveTask, .pipeline:
            false
        case .terminalConsumed, .none:
            true
        }
    }

    static func canResumeAfterStorageCandidateFailure(
        _ status: DownloadAttemptStatus
    ) -> Bool {
        switch status {
        case .queued, .preparing, .downloading, .interrupted, .awaitingEvidence,
             .preempting, .suspended, .cancelling, .finishing:
            true
        case .discarding, .removing, .completed, .failed, .cancelled:
            false
        }
    }

    func positive(_ value: Int64?) -> Int64? {
        guard let value, value > 0 else { return nil }
        return value
    }
}

extension DownloadEvent {
    var rejectsCurrentStorageCandidate: Bool {
        switch self {
        case .storeFailed, .reconciledStagedFileMissing:
            true
        default:
            false
        }
    }

    var isTerminalAttemptEvidence: Bool {
        switch self {
        // `networkClassChangedMidTransfer` steht hier wie `cellularStallConfirmed`: Beide entstehen
        // erst, NACHDEM der Systemauftrag sein Ende gemeldet hat — sie ersetzen `transferFailed`
        // auf demselben Weg. Anders als `preempted`, das nur eine Absicht ist und sein terminales
        // Ereignis noch erwartet (B-719).
        case .fileStaged, .taskCancelled, .transferFailed, .cellularStallConfirmed,
             .networkClassChangedMidTransfer,
             .taskSuspended, .transferContended, .resumeRejected,
             .reconciledTaskMissing, .stored, .storeFailed:
            true
        case .userRequestedCancel, .userRequestedRemove, .userRequestedRetry, .claimed,
             .preempted, .preemptionRequested, .preemptionWithdrawn,
             .firstByteDeadlineExpired, .cellularStallSuperseded, .failureSupersededByNetworkChange,
             .suspensionRequested, .parkedForOwnPlayback, .resumeClaimed,
             .sourceUnavailable,
             .startWillUseSynthesizedAddress, .taskStarted, .progressed,
             .reconciledTaskAlive, .reconciledStagedFilePresent,
             .reconciledStagedFileMissing, .reconciledStoredFileMissing:
            false
        }
    }

    var isHistoricalTerminalEvidence: Bool {
        switch self {
        case .taskCancelled, .transferFailed, .cellularStallConfirmed,
             .networkClassChangedMidTransfer, .taskSuspended, .transferContended, .resumeRejected:
            true
        default:
            false
        }
    }
}
