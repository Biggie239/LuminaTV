import Foundation
import SwiftData
import IPTVModels
import IPTVSync

extension DownloadRegistry {
    /// Prüfnähte für die Sperrordnung in `DownloadRegistry` (nur Tests, B-933). Produktionscode bindet sie nie.
    struct LockOrderProbe: Sendable {
        /// Nach Erfassung der Reset-Epoche und vor dem Katalogklammer-Sofortversuch.
        var beforeCatalogBracket: (@Sendable () -> Void)?
        /// Unmittelbar vor Reset-Tor und Sperrkiste (nach Urteil und Lesungen).
        var beforeOrderedWrite: (@Sendable () -> Void)?

        @TaskLocal static var current: LockOrderProbe?
    }

    /// Reiht einen neuen Download unter der verbindlichen Jugendschutz-Sperrordnung ein (B-933):
    /// Reset-Epoche vor dem Katalogsprung, bei aktiver Sperre Katalogklammer per Sofortversuch,
    /// Urteil fail-closed (`allowsMissingRow: false`), Schreiben synchron in
    /// `ActivityQuiesce.performGuardedWriteOrThrow` (außen) und `performOrderedMutation(at:)` (innen).
    ///
    /// Liefert `nil`, wenn die Sperre, ein Sperrwechsel oder ein laufender Katalogimport ablehnt.
    @discardableResult
    public func enqueueGuarded(
        _ request: DownloadRequest,
        lockBox: ContentLockSnapshotBox
    ) async throws -> DownloadSnapshot? {
        let target = Self.newDownloadTarget(for: request)
        let result = try await withCatalogBracketIfEnforcing(
            sourceID: request.sourceID, lockBox: lockBox
        ) { reading, resetEpoch -> DownloadSnapshot? in
            guard ContentLockResolver.verdict(
                for: target, snapshot: reading.snapshot, in: modelContext
            ) == .allowed else { return nil }
            let existing = try entry(
                streamID: request.streamID, sourceID: request.sourceID, kind: request.kind
            )
            if let existing, !(request.allowsCellular && !existing.allowsCellular) {
                return try snapshot(existing)
            }
            var saved: DownloadSnapshot?
            let applied = try performLockOrderedWrite(
                resetEpoch: resetEpoch, lockBox: lockBox, revision: reading.revision
            ) {
                saved = try persistEnqueue(request, existing: existing)
            }
            return applied ? saved : nil
        }
        return result ?? nil
    }

    /// **Atomarer Wiederanlauf samt optionaler Mobilfunk-Beförderung** unter der Sperrordnung (B-933):
    /// Hebt bei `allowsCellular == true` die Mobilfunk-Freigabe und setzt den Versuch in **einem**
    /// gespeicherten Schritt zurück. Bestehende Zeilen nutzen `ContentLockTarget.download`
    /// (`allowsMissingRow: true`, identisch zur Downloads-Liste). Lehnt die Sperre, ein Sperrwechsel,
    /// ein laufender Katalogimport oder der Zeilenzustand ab, wird weder `allowsCellular` noch der
    /// Versuch geändert.
    @discardableResult
    public func retryGuarded(
        id: UUID,
        allowsCellular: Bool,
        lockBox: ContentLockSnapshotBox
    ) async throws -> DownloadApplyResult {
        let operation = DownloadDoorOperation.event(.userRequestedRetry)
        let outcome: DownloadApplyResult
        do {
            outcome = try await performRetryGuarded(
                id: id, allowsCellular: allowsCellular, lockBox: lockBox
            )
        } catch {
            logDownloadWriteFailed(id: id, operation: operation)
            throw error
        }
        logDownloadTransition(
            id: id, operation: operation, from: outcome.fromStatus,
            outcome: outcome.accepted
                ? .accepted(to: outcome.snapshot?.status)
                : .rejected(outcome.rejection),
            reason: outcome.accepted ? outcome.snapshot?.failureReason : nil
        )
        return outcome
    }

    private func performRetryGuarded(
        id: UUID,
        allowsCellular: Bool,
        lockBox: ContentLockSnapshotBox
    ) async throws -> DownloadApplyResult {
        if remainingApplyFailures > 0 {
            remainingApplyFailures -= 1
            throw DownloadRegistryTransientReadFailure()
        }
        guard let initialRow = try downloadModel(id: id) else {
            return Self.rejectedRetry(snapshot: nil)
        }
        try validate(initialRow)
        let initialBefore = try snapshot(initialRow)
        let outcome = try await withCatalogBracketIfEnforcing(
            sourceID: initialBefore.sourceID, lockBox: lockBox
        ) { reading, resetEpoch -> DownloadApplyResult in
            try executeRetryInBracket(
                id: id, allowsCellular: allowsCellular, lockBox: lockBox,
                reading: reading, resetEpoch: resetEpoch
            )
        }
        return outcome ?? Self.rejectedRetry(snapshot: initialBefore)
    }

    /// Hebt die Mobilfunk-Freigabe genau einer bereits vorhandenen, noch wartenden oder aktiven
    /// Download-Zeile an (B-908 D2, B-933). Legt niemals eine inzwischen entfernte Zeile neu an.
    public func enableCellularIfPresent(id: UUID) throws {
        let resetEpoch = ActivityQuiesce.current.epoch
        try ActivityQuiesce.current.performGuardedWriteOrThrow(sinceEpoch: resetEpoch) {
            guard let download = try downloadModel(id: id), !download.allowsCellular else { return }
            let current = try currentAttempt(of: download)
            switch current.status.visibleStatus {
            case .queued, .preparing, .downloading, .preempting, .suspended:
                download.allowsCellular = true
                try saveUnifiedOrRollback()
            case .interrupted, .cancelling, .removing, .finishing,
                 .completed, .failed, .cancelled:
                break
            }
        }
    }
}

private extension DownloadRegistry {
    static func newDownloadTarget(for request: DownloadRequest) -> ContentLockTarget {
        .playable(
            sourceID: request.sourceID, kind: request.kind, streamID: request.streamID,
            groupTitle: request.groupTitle, seriesTitle: request.episodeSeriesTitle,
            allowsMissingRow: false, parentSeriesStreamID: request.parentSeriesStreamID,
            isXtreamEpisode: ContentLockTarget.isXtreamEpisode(
                kind: request.kind, seriesTitle: request.episodeSeriesTitle,
                normalizedStreamKey: request.normalizedStreamKey,
                parentSeriesStreamID: request.parentSeriesStreamID
            )
        )
    }

    static func rejectedRetry(snapshot: DownloadSnapshot?) -> DownloadApplyResult {
        DownloadApplyResult(
            accepted: false, rejection: .notApplicable,
            snapshot: snapshot, fromStatus: snapshot?.status
        )
    }

    func persistEnqueue(
        _ request: DownloadRequest, existing: OfflineDownload?
    ) throws -> DownloadSnapshot {
        if let existing {
            existing.allowsCellular = true
            try saveUnifiedOrRollback()
            return try snapshot(existing)
        }
        let download = OfflineDownload(
            streamID: request.streamID,
            sourceID: request.sourceID,
            kind: request.kind,
            displayTitle: request.displayTitle,
            episodeSeriesTitle: request.episodeSeriesTitle,
            containerExtension: request.containerExtension,
            normalizedStreamKey: request.normalizedStreamKey,
            allowsCellular: request.allowsCellular,
            providerArtworkURL: request.providerArtworkURL,
            groupTitle: request.groupTitle,
            parentSeriesStreamID: request.parentSeriesStreamID
        )
        let attempt = DownloadAttempt(
            downloadID: download.id, status: .queued, isPlaceholder: true
        )
        attach(attempt, to: download)
        download.currentAttemptID = attempt.attemptID
        modelContext.insert(download)
        try saveUnifiedOrRollback()
        return try snapshot(download)
    }

    func executeRetryInBracket(
        id: UUID, allowsCellular: Bool, lockBox: ContentLockSnapshotBox,
        reading: ContentLockSnapshotBox.Reading, resetEpoch: UInt64
    ) throws -> DownloadApplyResult {
        guard let download = try downloadModel(id: id) else {
            return Self.rejectedRetry(snapshot: nil)
        }
        try validate(download)
        let before = try snapshot(download)
        guard ContentLockResolver.verdict(
            for: .download(before), snapshot: reading.snapshot, in: modelContext
        ) == .allowed else {
            return Self.rejectedRetry(snapshot: before)
        }
        let current = try currentAttempt(of: download)
        let canRetry = current.status == .suspended
            || [.failed, .cancelled, .interrupted].contains(current.status.visibleStatus)
        guard canRetry else { return Self.rejectedRetry(snapshot: before) }
        let beforeStaged = ownedStagedAttemptIDs(download)
        let beforeStored = ownedStoredFilePaths(download)
        var applyResult: DownloadApplyResult?
        let applied = try performLockOrderedWrite(
            resetEpoch: resetEpoch, lockBox: lockBox, revision: reading.revision
        ) {
            if allowsCellular, !download.allowsCellular {
                download.allowsCellular = true
            }
            applyResult = try applyRetry(
                to: download, before: before,
                beforeStaged: beforeStaged, beforeStored: beforeStored
            )
        }
        if applied, let applyResult { return applyResult }
        return Self.rejectedRetry(snapshot: before)
    }

    func withCatalogBracketIfEnforcing<T>(
        sourceID: UUID?, lockBox: ContentLockSnapshotBox,
        _ work: (ContentLockSnapshotBox.Reading, UInt64) throws -> T
    ) async throws -> T? {
        let resetEpoch = ActivityQuiesce.current.epoch
        let initial = lockBox.reading
        guard initial.snapshot.isEnforcing else {
            return try work(initial, resetEpoch)
        }
        LockOrderProbe.current?.beforeCatalogBracket?()
        guard let sourceID else {
            return try work(lockBox.reading, resetEpoch)
        }
        return try await CatalogLockBracket.withBracketIfFree(sourceID: sourceID) {
            let fresh = lockBox.reading
            return try work(fresh, resetEpoch)
        }
    }

    func performLockOrderedWrite(
        resetEpoch: UInt64, lockBox: ContentLockSnapshotBox, revision: UInt64,
        _ body: () throws -> Void
    ) throws -> Bool {
        LockOrderProbe.current?.beforeOrderedWrite?()
        var entered = false
        try ActivityQuiesce.current.performGuardedWriteOrThrow(sinceEpoch: resetEpoch) {
            entered = try lockBox.performOrderedMutation(at: revision) {
                try body()
            }
        }
        return entered
    }
}
