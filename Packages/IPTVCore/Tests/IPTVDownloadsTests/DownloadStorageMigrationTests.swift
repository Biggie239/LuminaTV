import Foundation
import SwiftData
import Testing
import IPTVModels
@testable import IPTVSync
@testable import IPTVDownloads

private actor MigrationCallLog {
    private(set) var cancellations = 0
    private(set) var cleanups = 0
    private var cleanupFailuresRemaining: Int

    init(cleanupFailuresRemaining: Int = 0) {
        self.cleanupFailuresRemaining = cleanupFailuresRemaining
    }

    func cancel() { cancellations += 1 }

    func cleanup() throws {
        cleanups += 1
        if cleanupFailuresRemaining > 0 {
            cleanupFailuresRemaining -= 1
            throw DownloadFileStoreError(reason: .storageUnavailable)
        }
    }
}

@Suite struct DownloadStorageMigrationTests {
    @Test("Der Artefaktreset löscht ausschließlich die drei Downloadverzeichnisse")
    func artifactResetIsStrictlyScoped() throws {
        let root = try makeTemporaryDirectory()
        let downloadDirectories = ["Staging", "Files", "Artwork"]
        for name in downloadDirectories + ["Catalog"] {
            let directory = root.appending(path: name, directoryHint: .isDirectory)
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try Data(name.utf8).write(to: directory.appending(path: "sentinel"))
        }

        try DownloadArtifactReset(root: root).removeAll()

        for name in downloadDirectories {
            #expect(FileManager.default.fileExists(
                atPath: root.appending(path: name).path(percentEncoded: false)
            ) == false)
        }
        let catalogSentinel = root.appending(path: "Catalog/sentinel")
        #expect(try Data(contentsOf: catalogSentinel) == Data("Catalog".utf8))
    }

    @Test("Ein unterbrochener Reset setzt fort und lässt fremde lokale Daten bestehen")
    func interruptedResetResumesWithoutTouchingCatalogData() async throws {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let context = ModelContext(container)
        let legacy = DownloadedMedia(
            streamID: "legacy", sourceID: UUID(), kind: .vod, displayTitle: "Altfilm"
        )
        context.insert(legacy)
        context.insert(DownloadAttemptAlias(downloadID: legacy.id, attemptID: UUID()))
        context.insert(CachedChannel(streamID: "catalog", name: "Katalog bleibt"))
        try context.save()

        let calls = MigrationCallLog(cleanupFailuresRemaining: 1)
        let migrator = DownloadStorageMigrator(modelContainer: container)
        await #expect(throws: (any Error).self) {
            try await migrator.run(
                cancelLegacyTasks: { await calls.cancel() },
                removeDownloadArtifacts: { try await calls.cleanup() }
            )
        }

        let interrupted = try await migrator.snapshot()
        #expect(interrupted.phase == .artifactsPending)
        #expect(interrupted.hadLegacyDownloads)
        #expect(try context.fetchCount(FetchDescriptor<DownloadedMedia>()) == 0)
        #expect(try context.fetchCount(FetchDescriptor<DownloadAttemptAlias>()) == 0)
        #expect(try context.fetchCount(FetchDescriptor<CachedChannel>()) == 1)

        let completed = try await migrator.run(
            cancelLegacyTasks: { await calls.cancel() },
            removeDownloadArtifacts: { try await calls.cleanup() }
        )

        #expect(completed.phase == .complete)
        #expect(completed.noticePending)
        #expect(await calls.cancellations == 2)
        #expect(await calls.cleanups == 2)
        #expect(try context.fetchCount(FetchDescriptor<CachedChannel>()) == 1)
    }

    @Test("Ohne alte Downloadzeile entsteht kein Hinweis")
    func aliasesAndArtifactsAloneDoNotCreateANotice() async throws {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let context = ModelContext(container)
        context.insert(DownloadAttemptAlias(downloadID: UUID(), attemptID: UUID()))
        try context.save()
        let calls = MigrationCallLog()

        let result = try await DownloadStorageMigrator(modelContainer: container).run(
            cancelLegacyTasks: { await calls.cancel() },
            removeDownloadArtifacts: { try await calls.cleanup() }
        )

        #expect(result.phase == .complete)
        #expect(result.hadLegacyDownloads == false)
        #expect(result.noticePending == false)
    }

    @Test("Die Bestätigung löscht nur den ausstehenden Hinweis")
    func acknowledgingTheNoticePersistsExactlyOnce() async throws {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let context = ModelContext(container)
        context.insert(DownloadedMedia(
            streamID: "legacy", sourceID: UUID(), kind: .vod, displayTitle: "Altfilm"
        ))
        try context.save()
        let calls = MigrationCallLog()
        let migrator = DownloadStorageMigrator(modelContainer: container)
        _ = try await migrator.run(
            cancelLegacyTasks: { await calls.cancel() },
            removeDownloadArtifacts: { try await calls.cleanup() }
        )

        try await migrator.acknowledgeNotice()
        #expect(try await migrator.snapshot().noticePending == false)
        try await migrator.acknowledgeNotice()
        #expect(try await migrator.snapshot().noticePending == false)
    }
}
