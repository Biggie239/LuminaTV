import Foundation
import SwiftData
import IPTVModels

public enum DownloadRegistryError: Error, Sendable, Equatable {
    case invalidCurrentAttempt
}

/// Vorübergehender Lesefehler von `all()` — nur der Testweg, der den Rücknahmepfad nach
/// einem gescheiterten Zweitlesen herstellt.
struct DownloadRegistryTransientReadFailure: Error {}

@ModelActor
public actor DownloadRegistry {
    /// Wie oft `all()` als Nächstes scheitern soll. Produktiv immer null.
    var remainingAllReadFailures = 0

    /// Wie oft `apply` als Nächstes scheitern soll (Test-Naht für gescheiterte Schreibvorgänge).
    var remainingApplyFailures = 0

    func failNextApplies(_ count: Int) {
        remainingApplyFailures = count
    }

    func failNextAllReads(_ count: Int) {
        remainingAllReadFailures = count
    }

    /// Test-Naht: wird in `all()` nach dem Lesen und vor der Rückgabe abgewartet, sodass ein Test den
    /// Zeilenstand veralten lassen kann, den der Aufrufer gleich bekommt. Produktiv immer `nil`.
    var afterAllReadHook: (@Sendable () async -> Void)?

    func setAfterAllReadHook(_ hook: (@Sendable () async -> Void)?) {
        afterAllReadHook = hook
    }

    public func all() async throws -> [DownloadSnapshot] {
        if remainingAllReadFailures > 0 {
            remainingAllReadFailures -= 1
            throw DownloadRegistryTransientReadFailure()
        }
        let snapshots = try modelContext.fetch(FetchDescriptor<OfflineDownload>(
            sortBy: [SortDescriptor(\.createdAt, order: .reverse)]
        )).map(snapshot)
        if let afterAllReadHook { await afterAllReadHook() }
        return snapshots
    }

    public func download(id: UUID) throws -> DownloadSnapshot? {
        try downloadModel(id: id).map(snapshot)
    }

    public func download(
        streamID: String, sourceID: UUID, kind: ChannelKind
    ) throws -> DownloadSnapshot? {
        try entry(streamID: streamID, sourceID: sourceID, kind: kind).map(snapshot)
    }

    public func download(attemptID: UUID) throws -> DownloadSnapshot? {
        try attemptMatch(attemptID: attemptID)?.snapshot
    }

    /// Test-Helfer ohne Jugendschutz-Sperrordnung. Produktionscode nutzt `enqueueGuarded(_:lockBox:)`.
    @discardableResult
    func enqueue(
        streamID: String,
        sourceID: UUID,
        kind: ChannelKind,
        displayTitle: String,
        episodeSeriesTitle: String? = nil,
        containerExtension: String? = nil,
        normalizedStreamKey: String? = nil,
        allowsCellular: Bool = false,
        providerArtworkURL: String? = nil,
        groupTitle: String? = nil,
        parentSeriesStreamID: String? = nil
    ) throws -> DownloadSnapshot {
        if let existing = try entry(streamID: streamID, sourceID: sourceID, kind: kind) {
            if allowsCellular, !existing.allowsCellular {
                existing.allowsCellular = true
                try saveUnifiedOrRollback()
            }
            return try snapshot(existing)
        }
        let download = OfflineDownload(
            streamID: streamID,
            sourceID: sourceID,
            kind: kind,
            displayTitle: displayTitle,
            episodeSeriesTitle: episodeSeriesTitle,
            containerExtension: containerExtension,
            normalizedStreamKey: normalizedStreamKey,
            allowsCellular: allowsCellular,
            providerArtworkURL: providerArtworkURL,
            groupTitle: groupTitle,
            parentSeriesStreamID: parentSeriesStreamID
        )
        let attempt = DownloadAttempt(
            downloadID: download.id,
            status: .queued,
            isPlaceholder: true
        )
        attach(attempt, to: download)
        download.currentAttemptID = attempt.attemptID
        modelContext.insert(download)
        try saveUnifiedOrRollback()
        return try snapshot(download)
    }
}

extension DownloadRegistry {
    // Die eine atomare Schreibtür bildet Ereignisannahme, Zustandswechsel und konkrete
    // Folgeaufträge in einem nicht suspendierenden Registry-Schritt ab. Eine Aufteilung des
    // Kontrollflusses würde genau die Read-then-write-Fenster wieder öffnen, die sie verhindert.
    // Öffentlicher Eingang mit Protokollzeile: `apply` in `DownloadRegistry+Door.swift`.
    // swiftlint:disable:next cyclomatic_complexity function_body_length
    func applyEvent(_ event: DownloadEvent, to id: UUID) throws -> DownloadApplyResult {
        if remainingApplyFailures > 0 {
            remainingApplyFailures -= 1
            throw DownloadRegistryTransientReadFailure()
        }
        guard let download = try downloadModel(id: id) else {
            return DownloadApplyResult(
                accepted: false,
                rejection: .notApplicable,
                stagedAttemptIDsToRemove: event.assertedArtifacts.contains(.staged)
                    ? Set([event.attemptID].compactMap { $0 }) : [],
                snapshot: nil,
                fromStatus: nil
            )
        }
        try validate(download)
        let before = try snapshot(download)
        let beforeStaged = ownedStagedAttemptIDs(download)
        let beforeStored = ownedStoredFilePaths(download)

        if case let .claimed(attemptID) = event {
            return try applyClaim(
                attemptID: attemptID,
                to: download,
                before: before,
                beforeStaged: beforeStaged,
                beforeStored: beforeStored
            )
        }
        if case .userRequestedRetry = event {
            return try applyRetry(
                to: download,
                before: before,
                beforeStaged: beforeStaged,
                beforeStored: beforeStored
            )
        }
        if case .userRequestedRemove = event {
            return try applyRemovalIntent(
                to: download,
                before: before,
                beforeStaged: beforeStaged,
                beforeStored: beforeStored
            )
        }

        guard let target = try targetAttempt(for: event, in: download) else {
            let rejection: DownloadTransitionRejection = event.attemptID == nil
                ? .notApplicable : .staleAttempt
            return DownloadApplyResult(
                accepted: false,
                rejection: rejection,
                stagedAttemptIDsToRemove: rejection == .staleAttempt
                    && event.assertedArtifacts.contains(.staged)
                    ? Set([event.attemptID].compactMap { $0 }) : [],
                snapshot: before,
                fromStatus: before.status
            )
        }

        if target.status == .removing, event.isTerminalAttemptEvidence {
            detachAndDelete(target, from: download)
            let remaining = attempts(of: download)
            if let next = remaining.first {
                download.currentAttemptID = next.attemptID
            } else {
                modelContext.delete(download)
            }
            try saveUnifiedOrRollback(allowingMissingCurrentFor: download.id)
            return result(
                before: before,
                after: remaining.isEmpty ? nil : try snapshot(download),
                beforeStaged: beforeStaged,
                beforeStored: beforeStored,
                explicitStagedRemovals: [target.attemptID]
            )
        }

        guard case let .accepted(outcome) = DownloadAttemptTransition.outcome(
            from: target.status,
            attemptID: target.attemptID,
            event: event
        ) else {
            let stagedAttemptIDsToRemove: Set<UUID>
            if case .fileStaged = event,
               !DownloadAttemptTransition.legalArtifacts(in: target.status).contains(.staged) {
                stagedAttemptIDsToRemove = [target.attemptID]
            } else {
                stagedAttemptIDsToRemove = []
            }
            return DownloadApplyResult(
                accepted: false,
                rejection: .notApplicable,
                stagedAttemptIDsToRemove: stagedAttemptIDsToRemove,
                snapshot: before,
                fromStatus: before.status
            )
        }

        applyPayload(event, to: target, download: download)
        target.status = outcome.nextStatus
        target.failureReason = outcome.failureReason
        applyPostconditions(after: event, to: target)
        target.updatedAt = .now

        var cancellations: Set<UUID> = []
        var explicitStagedRemovals: Set<UUID> = []
        let wasCurrent = download.currentAttemptID == target.attemptID
        if !wasCurrent, case .fileStaged = event {
            let current = try currentAttempt(of: download)
            if current.status == .completed {
                explicitStagedRemovals.insert(target.attemptID)
                detachAndDelete(target, from: download)
            } else if current.status == .finishing {
                // Mehrere fertige Dateien bilden eine persistente Rückfallkette: Scheitert der
                // aktuelle Kandidat, wird zuerst die nächste vollständige Datei geprüft; scheitert
                // auch sie, führt ihre eigene Kante weiter zum exakt verdrängten laufenden Ersatz.
                // So geht weder eine fertige Datei noch dessen tatsächlicher Zustand verloren.
                target.storageFallbackAttemptID = current.storageFallbackAttemptID
                current.storageFallbackAttemptID = target.attemptID
            } else if current.status != .removing {
                target.storageFallbackAttemptID = current.attemptID
                download.currentAttemptID = target.attemptID
            }
        }

        if case .userRequestedCancel = event {
            for attempt in attempts(of: download) where attempt.id != target.id {
                if Self.holdsTransferSlot(attempt.status) {
                    attempt.status = .cancelling
                    cancellations.insert(attempt.attemptID)
                }
            }
            if Self.holdsTransferSlot(target.status) || outcome.nextStatus == .cancelling {
                cancellations.insert(target.attemptID)
            }
        }

        if case .stored = event, download.currentAttemptID == target.attemptID {
            target.storageFallbackAttemptID = nil
            for competitor in attempts(of: download) where competitor.id != target.id {
                // Dieselbe Frage wie beim Löschen: Eine Abbruchbarriere trägt nur, wenn ihr
                // Terminalereignis überhaupt noch zugesagt ist. Für einen gehaltenen Versuch, dessen
                // Auftrag der Startabgleich bereits als fehlend belegt hat, ist es das nicht — er
                // bliebe in `cancelling` stehen und hielte den einen Transfer-Platz bis zum
                // nächsten Kaltstart.
                if !competitor.isPlaceholder,
                   !Self.lacksSettlementAuthority(competitor.status) {
                    competitor.status = .cancelling
                    cancellations.insert(competitor.attemptID)
                } else {
                    explicitStagedRemovals.insert(competitor.attemptID)
                    detachAndDelete(competitor, from: download)
                }
            }
        } else if target.status == .failed || target.status == .cancelled {
            if !wasCurrent {
                explicitStagedRemovals.insert(target.attemptID)
                detachAndDelete(target, from: download)
            } else if event.rejectsCurrentStorageCandidate,
                      let fallback = storageFallback(for: target, in: download) {
                download.currentAttemptID = fallback.attemptID
                explicitStagedRemovals.insert(target.attemptID)
                detachAndDelete(target, from: download)
            } else {
                target.storageFallbackAttemptID = nil
            }
        }

        if !wasCurrent, event.isHistoricalTerminalEvidence,
           attempts(of: download).contains(where: { $0.id == target.id }) {
            explicitStagedRemovals.insert(target.attemptID)
            detachAndDelete(target, from: download)
        }

        try saveUnifiedOrRollback()
        let after = try snapshot(download)
        let promotion = promotionOrder(for: event, download: download)
        return result(
            before: before,
            after: after,
            beforeStaged: beforeStaged,
            beforeStored: beforeStored,
            promotions: promotion.map { [$0] } ?? [],
            explicitStagedRemovals: explicitStagedRemovals,
            cancellations: cancellations
        )
    }
}

extension DownloadRegistry {
    public func claimNextRunnable(
        networkClass: DownloadNetworkClass, heldSources: Set<UUID> = []
    ) throws -> DownloadClaimOutcome {
        let downloads = try modelContext.fetch(FetchDescriptor<OfflineDownload>(
            sortBy: [SortDescriptor(\.createdAt, order: .forward)]
        ))
        let snapshots = try downloads.map(snapshot)
        if let holder = try occupiedSlot(in: downloads) {
            return .idle(
                reason: .slotOccupied,
                shape: queueShape(snapshots, networkClass: networkClass, occupied: holder)
            )
        }
        let selection = try claimSelection(
            in: downloads, networkClass: networkClass, heldSources: heldSources
        )
        let shape = DownloadQueueIdleShape(
            queued: selection.queued, runnable: selection.runnable, occupied: nil
        )
        // Freigegebene Fortsetzungen gehen vor (B-859): Sie tragen einen Byte-Stand und wurden
        // ausdrücklich angefordert.
        guard let chosen = selection.released ?? selection.candidate else {
            return .idle(reason: selection.queued == 0 ? .noneQueued : .noneRunnable, shape: shape)
        }
        // Fortsetzen prägt keine neue Kennung: Der Fortsetzungsblock ist an die alte gebunden.
        let claimEvent: DownloadEvent = if selection.released != nil,
                                           let attemptID = chosen.currentAttemptID {
            .resumeClaimed(attemptID: attemptID)
        } else {
            .claimed(attemptID: UUID())
        }
        let applied = try apply(claimEvent, to: chosen.id)
        guard applied.accepted, let snapshot = applied.snapshot else {
            return .idle(reason: .claimRejected, shape: shape)
        }
        return .claimed(snapshot)
    }

    /// Wer als Nächstes drankommt, und wie viele warten (B-859: samt freigegebener Fortsetzungen).
    struct ClaimSelection {
        var candidate: OfflineDownload?
        var released: OfflineDownload?
        var queued = 0
        var runnable = 0
    }

    /// Die Auswahl des Claims, ohne ihn auszuführen.
    ///
    /// **Quellen mit einer noch nicht freigegebenen Zeile „Zugang anderswo genutzt"** (B-859):
    /// Ihre Geschwister laufen nicht an. Sie würden denselben Zugang belegen und den anderen
    /// Nutzer — und damit die wartende Zeile — erneut kappen. Die wartende Zeile selbst wird erst
    /// nach ihrer Freigabe gewählt; eine Zeile ohne Grund gilt als freigegeben.
    ///
    /// **Quellen unter einer Wiedergabe-Sperre** (B-859 PR 2, `heldSources`): Weder wartende noch
    /// zurückgestellte Zeilen laufen an, solange der Player die Quelle über das Netz spielt. Eine
    /// wegen der Wiedergabe zurückgestellte Zeile (`ownPlayback`) gilt ohne Sperre als freigegeben
    /// und setzt von selbst fort; `accessContended` wartet weiter auf „Jetzt fortsetzen". Dasselbe gilt
    /// für `remoteDevice` (B-860): Die Fremdbelegung hält die Quelle über `heldSources` zurück,
    /// bis sie endet oder verfällt.
    func claimSelection(
        in downloads: [OfflineDownload], networkClass: DownloadNetworkClass,
        heldSources: Set<UUID> = []
    ) throws -> ClaimSelection {
        let contendedSources = try contendedSources(in: downloads)
        var selection = ClaimSelection()
        for download in downloads {
            let current = try currentAttempt(of: download)
            let isReleased = current.status == .suspended
                && (current.suspensionReason == nil || current.suspensionReason == .ownPlayback
                    || current.suspensionReason == .remoteDevice)
            guard current.status.visibleStatus == .queued || isReleased else { continue }
            selection.queued += 1
            guard let sourceID = download.sourceID else {
                _ = try apply(.sourceUnavailable, to: download.id)
                continue
            }
            guard DownloadPolicy.isRunnable(
                      allowsCellular: download.allowsCellular,
                      cellularStalled: current.cellularStalled,
                      on: networkClass
                  ) else { continue }
            if heldSources.contains(sourceID) { continue }
            if !isReleased, contendedSources.contains(sourceID) { continue }
            selection.runnable += 1
            if isReleased {
                if selection.released == nil { selection.released = download }
            } else if selection.candidate == nil {
                selection.candidate = download
            }
        }
        return selection
    }

    /// Quellen mit einer wartenden Zeile „Zugang anderswo genutzt".
    private func contendedSources(in downloads: [OfflineDownload]) throws -> Set<UUID> {
        var sources: Set<UUID> = []
        for download in downloads {
            let current = try currentAttempt(of: download)
            if current.status == .suspended, current.suspensionReason == .accessContended,
               let sourceID = download.sourceID {
                sources.insert(sourceID)
            }
        }
        return sources
    }

    func requestRemoval(id: UUID) throws -> DownloadRemovalRequestResult {
        guard let download = try downloadModel(id: id) else {
            return .rejected(DownloadApplyResult(
                accepted: false, rejection: .notApplicable, snapshot: nil, fromStatus: nil
            ))
        }
        if attempts(of: download).contains(where: {
            Self.holdsTransferSlot($0.status) || $0.status == .finishing
        }) {
            let result = try apply(.userRequestedRemove, to: id)
            return result.accepted ? .removalIntentStored(result) : .rejected(result)
        }
        let result = try remove(id: id)
        return result.accepted ? .rowRemoved(result) : .rejected(result)
    }

    // Öffentlicher Eingang mit Protokollzeile: `finalizeRemoval` in `DownloadRegistry+Door.swift`.
    func finalizeRemovalRow(id: UUID, attemptID: UUID?) throws -> DownloadApplyResult {
        guard let download = try downloadModel(id: id) else {
            return DownloadApplyResult(
                accepted: false, rejection: .notApplicable, snapshot: nil, fromStatus: nil
            )
        }
        let remaining = attempts(of: download)
        guard remaining.isEmpty else {
            return DownloadApplyResult(
                accepted: false,
                rejection: .notApplicable,
                snapshot: try snapshotIfPossible(download),
                fromStatus: try snapshotIfPossible(download)?.status
            )
        }
        modelContext.delete(download)
        try saveUnifiedOrRollback(allowingMissingCurrentFor: id)
        return DownloadApplyResult(
            accepted: true,
            rejection: nil,
            snapshot: nil,
            fromStatus: .removing
        )
    }

    func attemptMatch(attemptID: UUID) throws -> DownloadAttemptMatch? {
        guard let attempt = try attemptModel(id: attemptID),
              let download = try downloadModel(id: attempt.downloadID) else { return nil }
        return DownloadAttemptMatch(
            snapshot: try snapshot(download),
            role: download.currentAttemptID == attemptID ? .current : .retained,
            resumeStatus: download.currentAttemptID == attemptID ? nil : attempt.status.visibleStatus,
            cellularSynthesized: attempt.cellularSynthesized,
            cellularStalled: attempt.cellularStalled,
            awaitsTerminalEvent: attempt.status == .cancelling || attempt.status == .removing
        )
    }

}
