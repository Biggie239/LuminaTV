import Foundation
import SwiftData
import IPTVModels

public struct DownloadStorageMigrationSnapshot: Sendable, Equatable {
    public let version: Int
    public let phase: DownloadStorageMigrationPhase
    public let hadLegacyDownloads: Bool
    public let noticePending: Bool
}

/// Die einmalige, wiederaufnehmbare Reset-Grenze vor dem Start des Downloaddienstes (B-699).
/// Katalog- und Nutzerdaten werden nie angefasst; nur die fünf lokalen Downloadtypen gehören ihr.
@ModelActor
public actor DownloadStorageMigrator {
    public static let currentVersion = 1

    public func run(
        cancelLegacyTasks: @Sendable () async throws -> Void,
        removeDownloadArtifacts: @Sendable () async throws -> Void
    ) async throws -> DownloadStorageMigrationSnapshot {
        var state = try migrationState()
        if state.version >= Self.currentVersion, state.phase == .complete {
            return snapshot(of: state)
        }

        if state.phase == .notStarted {
            do {
                let hadLegacyDownloads = try modelContext.fetchCount(
                    FetchDescriptor<DownloadedMedia>()
                ) > 0
                try deleteAll(DownloadAttemptAlias.self)
                try deleteAll(DownloadedMedia.self)
                try deleteAll(OfflineDownload.self)
                try deleteAll(DownloadAttempt.self)
                state.version = Self.currentVersion
                state.hadLegacyDownloads = hadLegacyDownloads
                state.noticePending = hadLegacyDownloads
                state.phase = .artifactsPending
                try modelContext.saveUnlessResetting()
            } catch {
                modelContext.rollback()
                throw error
            }
        }

        // Beide Wirkungen sind idempotent und bleiben absichtlich außerhalb der Store-Transaktion.
        // Stirbt der Prozess dazwischen, steht `artifactsPending` bereits dauerhaft und der nächste
        // Start wiederholt nur diese sicheren Schritte.
        try await cancelLegacyTasks()
        try await removeDownloadArtifacts()

        state = try migrationState()
        state.phase = .complete
        state.version = Self.currentVersion
        try saveOrRollback()
        return snapshot(of: state)
    }

    public func snapshot() throws -> DownloadStorageMigrationSnapshot {
        snapshot(of: try migrationState())
    }

    public func acknowledgeNotice() throws {
        let state = try migrationState()
        guard state.noticePending else { return }
        state.noticePending = false
        try saveOrRollback()
    }

    private func migrationState() throws -> DownloadStorageMigrationState {
        if let state = try modelContext.fetch(
            FetchDescriptor<DownloadStorageMigrationState>()
        ).first {
            return state
        }
        let state = DownloadStorageMigrationState(version: Self.currentVersion)
        modelContext.insert(state)
        try saveOrRollback()
        return state
    }

    private func deleteAll<T: PersistentModel>(_ type: T.Type) throws {
        for model in try modelContext.fetch(FetchDescriptor<T>()) {
            modelContext.delete(model)
        }
    }

    private func saveOrRollback() throws {
        do {
            try modelContext.saveUnlessResetting()
        } catch {
            modelContext.rollback()
            throw error
        }
    }

    private func snapshot(
        of state: DownloadStorageMigrationState
    ) -> DownloadStorageMigrationSnapshot {
        DownloadStorageMigrationSnapshot(
            version: state.version,
            phase: state.phase,
            hadLegacyDownloads: state.hadLegacyDownloads,
            noticePending: state.noticePending
        )
    }
}
