import Foundation
import SwiftData
import Testing
import IPTVModels
@testable import IPTVSync
@testable import IPTVDownloads

@Suite struct DownloadUnifiedSchemaTests {
    @Test("Die drei neuen Downloadtypen sind ausschließlich lokal registriert")
    func unifiedDownloadTypesAreLocalOnly() {
        let local = Set(ModelContainerFactory.localTypes.map(ObjectIdentifier.init))
        let synced = Set(ModelContainerFactory.syncedTypes.map(ObjectIdentifier.init))
        let expected = [
            ObjectIdentifier(OfflineDownload.self),
            ObjectIdentifier(DownloadAttempt.self),
            ObjectIdentifier(DownloadStorageMigrationState.self)
        ]

        for identifier in expected {
            #expect(local.contains(identifier))
            #expect(synced.contains(identifier) == false)
        }
    }

    @Test("Das Löschen eines Downloads löscht alle eigenen Versuche und keinen fremden")
    func deletingAParentCascadesOnlyToItsAttempts() throws {
        let schema = Schema([OfflineDownload.self, DownloadAttempt.self])
        let container = try ModelContainer(
            for: schema,
            configurations: ModelConfiguration(schema: schema, isStoredInMemoryOnly: true)
        )
        let context = ModelContext(container)
        let first = OfflineDownload(
            streamID: "first", sourceID: UUID(), kind: .vod, displayTitle: "Erster"
        )
        let second = OfflineDownload(
            streamID: "second", sourceID: UUID(), kind: .vod, displayTitle: "Zweiter"
        )
        let firstAttempt = DownloadAttempt(downloadID: first.id, status: .downloading)
        let secondAttempt = DownloadAttempt(downloadID: second.id, status: .queued)
        first.attempts = [firstAttempt]
        first.currentAttemptID = firstAttempt.attemptID
        second.attempts = [secondAttempt]
        second.currentAttemptID = secondAttempt.attemptID
        context.insert(first)
        context.insert(second)
        try context.save()

        context.delete(first)
        try context.save()

        let downloads = try context.fetch(FetchDescriptor<OfflineDownload>())
        let attempts = try context.fetch(FetchDescriptor<DownloadAttempt>())
        #expect(downloads.map(\.id) == [second.id])
        #expect(attempts.map(\.attemptID) == [secondAttempt.attemptID])
    }

    @Test("Der Resetfortschritt überlebt einen echten Neustart")
    func migrationStatePersistsItsResumePoint() throws {
        let directory = try makeTemporaryDirectory()
        let storeURL = directory.appending(path: "migration.store")
        let schema = Schema([DownloadStorageMigrationState.self])
        do {
            let container = try ModelContainer(
                for: schema,
                configurations: ModelConfiguration(schema: schema, url: storeURL)
            )
            let context = ModelContext(container)
            context.insert(DownloadStorageMigrationState(
                version: 1,
                phase: .artifactsPending,
                hadLegacyDownloads: true,
                noticePending: false
            ))
            try context.save()
        }

        let reopened = try ModelContainer(
            for: schema,
            configurations: ModelConfiguration(schema: schema, url: storeURL)
        )
        let state = try #require(
            ModelContext(reopened).fetch(FetchDescriptor<DownloadStorageMigrationState>()).first
        )
        #expect(state.version == 1)
        #expect(state.phase == .artifactsPending)
        #expect(state.hadLegacyDownloads)
        #expect(state.noticePending == false)
    }
}
