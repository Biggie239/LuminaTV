import Foundation
import SwiftData
import Testing
import IPTVModels
import IPTVProviders
@testable import IPTVSync

@Suite struct ActivityQuiesceTests {
    @Test func startAfterEngageDoesNotRunWork() {
        let gate = ActivityQuiesce()
        var started = 0
        func start() -> Bool {
            guard gate.mayStart() else { return false }
            started += 1
            return true
        }

        #expect(start())
        gate.engage()
        #expect(!start())
        #expect(started == 1)

        gate.release()
        #expect(start())
        #expect(started == 2)
    }

    @Test func importDoesNotOpenAWindowAfterEngage() async throws {
        let gate = ActivityQuiesce()
        gate.engage()

        let container = try ModelContainerFactory.makeInMemoryContainer()
        let cache = ChannelCacheRepository.make(modelContainer: container)
        let importer = SourceImporter(
            transport: HTTPTransport { _ in
                Issue.record("Import darf nach der Sperre keinen Transport anfassen")
                throw URLError(.notConnectedToInternet)
            },
            store: InMemoryCredentialStore(),
            cache: cache
        )

        let source = SourceSnapshot(
            id: UUID(), kind: .m3uURL, displayName: "Reset",
            credentialRef: UUID(), createdAt: Date()
        )
        await ActivityQuiesce.$current.withValue(gate) {
            await #expect(throws: ActivityQuiesced.self) {
                _ = try await importer.import(source)
            }
        }
        #expect(!ImportActivityRegistry.shared.isImporting(sourceID: source.id))
    }

    @Test func deletedSourceCacheCleanupDoesNotStartAfterEngage() async throws {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let sourceID = UUID()
        let context = ModelContext(container)
        context.insert(CachedChannel(name: "Waise", sourceID: sourceID))
        try context.save()

        let gate = ActivityQuiesce()
        gate.engage()
        let cache = ChannelCacheRepository.make(modelContainer: container)
        try await ActivityQuiesce.$current.withValue(gate) {
            try await cache.removeCachesForDeletedSources()
        }

        #expect(try ModelContext(container).fetchCount(FetchDescriptor<CachedChannel>()) == 1)

        gate.release()
        try await ActivityQuiesce.$current.withValue(gate) {
            try await cache.removeCachesForDeletedSources()
        }
        #expect(try ModelContext(container).fetchCount(FetchDescriptor<CachedChannel>()) == 0)
    }

    @Test func healDoesNotWriteADirectoryAfterEngage() async throws {
        let gate = ActivityQuiesce()
        gate.engage()
        let coordinator = SeriesDirectoryHealCoordinator()
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let sourceID = UUID()
        try seedSource(sourceID: sourceID, in: container)
        let seed = ModelContext(container)
        seed.insert(CachedChannel(
            streamID: "e1", name: "Serie A S01E01", groupTitle: "Serien",
            kind: .series, sourceID: sourceID, normalizedStreamKey: "key-e1", importOrder: 0
        ))
        try seed.save()

        await ActivityQuiesce.$current.withValue(gate) {
            await coordinator.ensureHealed(container: container, sourceID: sourceID)
        }

        #expect(try ModelContext(container).fetchCount(FetchDescriptor<CachedSeries>()) == 0)
    }

    @Test func resetStartGateRefusesWhenResetIsIncomplete() throws {
        let gate = ActivityQuiesce()
        gate.engage(.resetIncomplete)
        try ActivityQuiesce.$current.withValue(gate) {
            let refusal = try #require(ResetGate.refuse())
            #expect(refusal.reason == .resetIncomplete)
            #expect(throws: ActivityQuiesced.self) {
                try ResetGate.allowOrThrow()
            }
        }
    }

    @Test func recordRefusalStoresTheReasonAndClearsAfterRelease() {
        let gate = ActivityQuiesce()
        gate.engage(.resetIncomplete)
        var slot: ActivityQuiesced?
        ActivityQuiesce.$current.withValue(gate) {
            #expect(ResetGate.recordRefusal(&slot))
            #expect(slot?.reason == .resetIncomplete)
        }
        gate.release()
        ActivityQuiesce.$current.withValue(gate) {
            #expect(!ResetGate.recordRefusal(&slot))
            #expect(slot == nil)
        }
    }

    @Test func cloudKitLastSyncWriteIsSkippedWhileAResetIsRunning() {
        let domain = "de.lokalwerk.iptv.reset-icloud-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: domain)!
        defer { defaults.removePersistentDomain(forName: domain) }
        let gate = ActivityQuiesce()
        gate.engage()
        ActivityQuiesce.$current.withValue(gate) {
            CloudKitLastSyncPersistence.set(
                Date(timeIntervalSince1970: 50),
                accountID: "KONTO-A",
                defaults: defaults
            )
        }
        #expect(CloudKitLastSyncPersistence.stored(defaults: defaults) == nil)

        gate.release()
        ActivityQuiesce.$current.withValue(gate) {
            CloudKitLastSyncPersistence.set(
                Date(timeIntervalSince1970: 50),
                accountID: "KONTO-A",
                defaults: defaults
            )
        }
        #expect(CloudKitLastSyncPersistence.stored(defaults: defaults)?.accountID == "KONTO-A")
    }

    @Test func writeUnlessResettingSkipsWhileAResetIsRunning() {
        let domain = "de.lokalwerk.iptv.reset-defaults-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: domain)!
        defer { defaults.removePersistentDomain(forName: domain) }
        let gate = ActivityQuiesce()
        gate.engage()
        ActivityQuiesce.$current.withValue(gate) {
            ResetGate.writeUnlessResetting("neu", forKey: "activeSourceID", defaults: defaults)
        }
        #expect(defaults.object(forKey: "activeSourceID") == nil)

        gate.release()
        ActivityQuiesce.$current.withValue(gate) {
            ResetGate.writeUnlessResetting("neu", forKey: "activeSourceID", defaults: defaults)
        }
        #expect(defaults.string(forKey: "activeSourceID") == "neu")
    }

    @Test func groupHealDoesNotWriteAfterEngage() async throws {
        let gate = ActivityQuiesce()
        gate.engage()
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let sourceID = UUID()
        try seedSource(sourceID: sourceID, in: container)
        let seed = ModelContext(container)
        seed.insert(CachedChannel(
            streamID: "l1", name: "Das Erste", groupTitle: "DE",
            kind: .live, sourceID: sourceID
        ))
        try seed.save()

        let repo = ChannelCacheRepository.make(modelContainer: container)
        try await ActivityQuiesce.$current.withValue(gate) {
            let groups = try await repo.liveGroups(sourceIDs: [sourceID], locks: .off)
            #expect(groups.isEmpty)
        }
        #expect(try ModelContext(container).fetchCount(FetchDescriptor<CachedChannelGroup>()) == 0)
    }
}
