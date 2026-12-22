import Foundation
import IPTVModels

extension DownloadRegistry {
    func applyClaim(
        attemptID: UUID,
        to download: OfflineDownload,
        before: DownloadSnapshot,
        beforeStaged: Set<UUID>,
        beforeStored: Set<String>
    ) throws -> DownloadApplyResult {
        let current = try currentAttempt(of: download)
        guard current.status.visibleStatus == .queued else {
            return DownloadApplyResult(
                accepted: false, rejection: .notApplicable,
                snapshot: before, fromStatus: before.status
            )
        }
        if current.isPlaceholder {
            current.attemptID = attemptID
            current.isPlaceholder = false
            current.status = .preparing
            download.currentAttemptID = attemptID
        } else {
            let replacement = DownloadAttempt(
                downloadID: download.id, attemptID: attemptID, status: .preparing
            )
            attach(replacement, to: download)
            download.currentAttemptID = attemptID
        }
        try saveUnifiedOrRollback()
        return result(
            before: before,
            after: try snapshot(download),
            beforeStaged: beforeStaged,
            beforeStored: beforeStored
        )
    }

    func applyRetry(
        to download: OfflineDownload,
        before: DownloadSnapshot,
        beforeStaged: Set<UUID>,
        beforeStored: Set<String>
    ) throws -> DownloadApplyResult {
        let current = try currentAttempt(of: download)
        if current.status == .suspended {
            // **„Jetzt fortsetzen"** (B-859): Der Versuch bleibt, wie er ist — Kennung, Bytes,
            // Fortsetzungsblock. Nur der Grund fällt; eine Zeile ohne Grund gilt als freigegeben,
            // und erst der nächste Claim setzt sie fort. Idempotent, falls schon freigegeben.
            current.suspensionReason = nil
            current.updatedAt = .now
            try saveUnifiedOrRollback()
            return result(
                before: before,
                after: try snapshot(download),
                beforeStaged: beforeStaged,
                beforeStored: beforeStored
            )
        }
        guard [.failed, .cancelled, .interrupted].contains(current.status.visibleStatus) else {
            return DownloadApplyResult(
                accepted: false, rejection: .notApplicable,
                snapshot: before, fromStatus: before.status
            )
        }
        let expectedByteCount = current.expectedByteCount
        var cancellations: Set<UUID> = []
        for attempt in attempts(of: download) {
            if !attempt.isPlaceholder, Self.mayStillHaveLiveTask(attempt.status) {
                cancellations.insert(attempt.attemptID)
            }
            detachAndDelete(attempt, from: download)
        }
        let replacement = DownloadAttempt(
            downloadID: download.id,
            status: .queued,
            isPlaceholder: true
        )
        replacement.expectedByteCount = expectedByteCount
        attach(replacement, to: download)
        download.currentAttemptID = replacement.attemptID
        try saveUnifiedOrRollback()
        return result(
            before: before,
            after: try snapshot(download),
            beforeStaged: beforeStaged,
            beforeStored: beforeStored,
            cancellations: cancellations
        )
    }

    /// **Eine Löschbarriere trägt nur, wenn jemand sie auch wieder auflöst.**
    ///
    /// `settlementAuthority` beantwortet genau diese Frage. Für einen gehaltenen Versuch, dessen
    /// Terminalereignis bereits verbraucht ist oder für den nie eines zugesagt war, ist niemand
    /// zuständig: Er bliebe in `removing` stehen, hielte den einen Transfer-Platz und legte damit
    /// die gesamte Warteschlange bis zum nächsten Kaltstart still. Solche Versuche werden deshalb
    /// sofort verworfen. Eine später doch noch eintreffende Meldung findet ihre Zeile nicht mehr
    /// und räumt ihre Zwischenablage-Datei über den Stale-Pfad der Schreibtür.
    ///
    /// Der aktuelle Versuch ist ausgenommen, und zwar belegt: Für ihn holt der Coordinator den
    /// Ausschluss nach dem Speichern der Absicht selbst nach. Damit bleibt nach diesem Schritt
    /// höchstens eine einzige Barriere ohne eigenes Terminalereignis übrig — die aktuelle —, und
    /// die Zeile findet ihr Ende ohne einen zweiten Durchlauf.
    func applyRemovalIntent(
        to download: OfflineDownload,
        before: DownloadSnapshot,
        beforeStaged: Set<UUID>,
        beforeStored: Set<String>
    ) throws -> DownloadApplyResult {
        var cancellations: Set<UUID> = []
        var explicitStagedRemovals: Set<UUID> = []
        for attempt in attempts(of: download) {
            if attempt.attemptID != download.currentAttemptID,
               Self.lacksSettlementAuthority(attempt.status) {
                explicitStagedRemovals.insert(attempt.attemptID)
                detachAndDelete(attempt, from: download)
                continue
            }
            if Self.holdsTransferSlot(attempt.status) || attempt.status == .awaitingEvidence {
                cancellations.insert(attempt.attemptID)
            }
            attempt.status = .removing
        }
        try saveUnifiedOrRollback()
        return result(
            before: before,
            after: try snapshot(download),
            beforeStaged: beforeStaged,
            beforeStored: beforeStored,
            explicitStagedRemovals: explicitStagedRemovals,
            cancellations: cancellations
        )
    }

    func removeDownload(
        id: UUID,
        requiresIdle: Bool
    ) throws -> DownloadApplyResult {
        guard let download = try downloadModel(id: id) else {
            return DownloadApplyResult(
                accepted: false, rejection: .notApplicable, snapshot: nil, fromStatus: nil
            )
        }
        let before = try snapshot(download)
        let allAttempts = attempts(of: download)
        let removableStatuses: Set<DownloadAttemptStatus> = [
            .awaitingEvidence, .completed, .failed, .cancelled,
        ]
        let hasNonRemovableAttempt = allAttempts.contains {
            !removableStatuses.contains($0.status)
        }
        if (requiresIdle && hasNonRemovableAttempt)
            || (!requiresIdle && allAttempts.contains(where: {
                Self.holdsTransferSlot($0.status) || $0.status == .finishing
            })) {
            return DownloadApplyResult(
                accepted: false, rejection: .notApplicable,
                snapshot: before, fromStatus: before.status
            )
        }
        let staged = ownedStagedAttemptIDs(download)
        let stored = ownedStoredFilePaths(download)
        modelContext.delete(download)
        try saveUnifiedOrRollback(allowingMissingCurrentFor: id)
        return DownloadApplyResult(
            accepted: true,
            rejection: nil,
            stagedAttemptIDsToRemove: staged,
            storedFilePathsToRemove: stored,
            snapshot: before,
            fromStatus: before.status
        )
    }

    func result(
        before: DownloadSnapshot,
        after: DownloadSnapshot?,
        beforeStaged: Set<UUID>,
        beforeStored: Set<String>,
        promotions: Set<DownloadStagedFilePromotion> = [],
        explicitStagedRemovals: Set<UUID> = [],
        cancellations: Set<UUID> = []
    ) -> DownloadApplyResult {
        let id = before.id
        let download = try? downloadModel(id: id)
        let afterStaged = download.map(ownedStagedAttemptIDs) ?? []
        let afterStored = download.map(ownedStoredFilePaths) ?? []
        return DownloadApplyResult(
            accepted: true,
            rejection: nil,
            stagedFilesToPromote: promotions,
            stagedAttemptIDsToRemove: beforeStaged.subtracting(afterStaged)
                .union(explicitStagedRemovals),
            storedFilePathsToRemove: beforeStored.subtracting(afterStored),
            attemptIDsToCancel: cancellations,
            snapshot: after,
            fromStatus: before.status
        )
    }

    func promotionOrder(
        for event: DownloadEvent,
        download: OfflineDownload
    ) -> DownloadStagedFilePromotion? {
        let resumesStagedPromotion: Bool
        switch event {
        case .fileStaged, .reconciledStagedFilePresent:
            resumesStagedPromotion = true
        default:
            resumesStagedPromotion = false
        }
        guard resumesStagedPromotion,
              let eventAttemptID = event.attemptID,
              download.currentAttemptID == eventAttemptID,
              let attempt = attempts(of: download).first(where: { $0.attemptID == eventAttemptID }),
              attempt.status == .finishing,
              let path = attempt.relativeFilePath else { return nil }
        return DownloadStagedFilePromotion(
            attemptID: eventAttemptID,
            relativeFilePath: path,
            expectedByteCount: attempt.expectedByteCount
        )
    }

    func applyPayload(
        _ event: DownloadEvent,
        to attempt: DownloadAttempt,
        download: OfflineDownload
    ) {
        switch event {
        case let .taskStarted(_, expectedByteCount):
            attempt.expectedByteCount = positive(expectedByteCount)
        case .startWillUseSynthesizedAddress:
            attempt.cellularSynthesized = true
        case let .progressed(_, byteCount, expectedByteCount):
            attempt.byteCount = max(byteCount, 0)
            if let expected = positive(expectedByteCount) {
                attempt.expectedByteCount = expected
            }
        case let .fileStaged(attemptID, containerExtension):
            attempt.relativeFilePath = DownloadFileName(
                attemptID: attemptID,
                containerExtension: containerExtension ?? download.containerExtension
            ).value
        case let .firstByteDeadlineExpired(_, confirmsStall):
            attempt.cellularStalled = confirmsStall
        case .cellularStallConfirmed:
            attempt.cellularStalled = true
        case .cellularStallSuperseded:
            attempt.cellularStalled = false
        case let .stored(_, byteCount):
            attempt.byteCount = max(byteCount, 0)
        default:
            applySuspensionPayload(event, to: attempt)
        }
    }

    /// Die Nutzlast der Zurückstellung (B-859): der Grund, mit dem die Zeile warten wird.
    private func applySuspensionPayload(_ event: DownloadEvent, to attempt: DownloadAttempt) {
        if case let .suspensionRequested(_, reason) = event { attempt.suspensionReason = reason }
        // Der Park-Übergang führt ohne Anforderung nach `suspended` und trägt seinen Grund selbst.
        if case .parkedForOwnPlayback = event { attempt.suspensionReason = .ownPlayback }
    }

    /// Die Nachbedingungen von `suspended` (B-859).
    private func applySuspensionPostconditions(
        after event: DownloadEvent, to attempt: DownloadAttempt
    ) {
        // Der Grund gilt nur, solange die Zeile wartet oder auf dem Weg dorthin ist.
        if attempt.status != .suspended, attempt.status != .preempting {
            attempt.suspensionReason = nil
        }
        guard attempt.status == .suspended else { return }
        switch event {
        case let .taskSuspended(_, resumable), let .transferContended(_, resumable):
            // Ohne Fortsetzungsblock beginnt das Fortsetzen bei null; der Stand der Zeile darf das
            // nicht anders behaupten.
            if !resumable { attempt.byteCount = 0 }
            // Eine Zeile ohne Grund gälte als freigegeben. Ein Ereignis, das sie in den
            // Wartezustand führt, ohne dass `suspensionRequested` einen Grund gesetzt hätte
            // (Kappung des Anbieters), wartet deshalb wegen des Zugangs.
            if attempt.suspensionReason == nil { attempt.suspensionReason = .accessContended }
        default:
            break
        }
    }

    func applyPostconditions(after event: DownloadEvent, to attempt: DownloadAttempt) {
        if !DownloadAttemptTransition.legalArtifacts(in: attempt.status).contains(.stored) {
            attempt.relativeFilePath = nil
        }
        if attempt.status == .queued { attempt.byteCount = 0 }
        applySuspensionPostconditions(after: event, to: attempt)
        if attempt.status != .queued, attempt.status != .preempting {
            attempt.cellularStalled = false
        }
        let preservesReconcileEvidence: Bool = if case .reconciledTaskMissing = event {
            attempt.status == .queued
        } else {
            false
        }
        if !preservesReconcileEvidence, !Self.carriesSystemAttempt(attempt.status) {
            attempt.cellularSynthesized = false
        }
    }
}
