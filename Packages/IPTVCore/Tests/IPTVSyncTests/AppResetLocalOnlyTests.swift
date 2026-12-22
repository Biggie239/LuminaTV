import Foundation
import SwiftData
import Testing
import IPTVModels
@testable import IPTVSync

@Suite struct AppResetLocalOnlyTests {
    @Test func usesOnlyLocalSideEffects() async throws {
        let env = try ResetTestEnvironment()
        try env.seed()
        let eraser = RecordingStoreEraser()

        try await ActivityQuiesce.$current.withValue(env.quiesce) {
            try await env.makeEngine(storeEraser: eraser).run(scope: .ownLocal)
        }

        #expect(eraser.count == 1)
        #expect(env.keychain.count == 0)
        #expect(env.keychain.localCount == 1)
        #expect(!env.fileExists)
        #expect(env.defaults.bool(forKey: CloudKitSyncPreference.syncDisabledKey))
        #expect(try env.syncedCount() > 0)
        #expect(try env.resetSignalCount() == 0)
    }

    @Test func modelContainerResetLeavesTheLocalStoreEmpty() throws {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let context = ModelContext(container)
        context.insert(Source(kind: .xtream, displayName: "Lokal", credentialRef: UUID()))
        context.insert(CachedChannel(name: "Kanal", sourceID: UUID()))
        try context.save()

        try ModelContainerReset(container: container).erase()

        let freshContext = ModelContext(container)
        #expect(try freshContext.fetchCount(FetchDescriptor<Source>()) == 0)
        #expect(try freshContext.fetchCount(FetchDescriptor<CachedChannel>()) == 0)
    }

    @Test(arguments: AppResetPlan.steps(for: .ownLocal))
    func resumesWithItsCloudFreeScopeAfterEveryPersistedStep(
        interruptedAfter step: AppResetStep
    ) async throws {
        let env = try ResetTestEnvironment()
        try env.seed()
        let eraser = RecordingStoreEraser()
        let engine = env.makeEngine(interruptAfter: step, storeEraser: eraser)

        await #expect(throws: AppResetError.self) {
            try await ActivityQuiesce.$current.withValue(env.quiesce) {
                try await engine.run(scope: .ownLocal)
            }
        }
        #expect(env.stateStore.load().scope == .ownLocal)
        #expect(env.defaults.bool(forKey: CloudKitSyncPreference.syncDisabledKey))

        try await ActivityQuiesce.$current.withValue(env.quiesce) {
            try await engine.run()
        }

        let terminalRetryCount = step == AppResetPlan.steps(for: .ownLocal).last ? 2 : 1
        #expect(env.keychain.count == 0)
        #expect(env.keychain.localCount == terminalRetryCount)
        #expect(eraser.count == terminalRetryCount)
    }

    @Test func markerClearRetryDoesNotFallBackToCloudDeletion() async throws {
        let env = try ResetTestEnvironment()
        try env.seed()
        let stateStore = OnceFailingClearStore()
        let eraser = RecordingStoreEraser()
        let engine = AppResetEngine(
            stateStore: stateStore,
            container: env.container,
            files: env.fileCleaner,
            keychain: env.keychain,
            userDefaults: PersistentDomainReset(defaults: env.defaults, domainName: env.domainName),
            participants: [env.participant],
            runLock: env.runLock,
            storeEraser: eraser,
            afterStep: { _ in }
        )

        await #expect(throws: AppResetError.markerClearFailed) {
            try await ActivityQuiesce.$current.withValue(env.quiesce) {
                try await engine.run(scope: .ownLocal)
            }
        }
        #expect(try env.syncedCount() > 0)

        try await ActivityQuiesce.$current.withValue(env.quiesce) {
            try await engine.run()
        }

        #expect(try env.syncedCount() > 0)
        #expect(try env.resetSignalCount() == 0)
        #expect(env.keychain.count == 0)
        #expect(env.keychain.localCount == 2)
        #expect(eraser.count == 2)
    }

    /// Der Controller baut bei „Wiederholen“ eine **neue** Engine. Ohne übergebenen Scope wäre
    /// das die Altfolge mit `deleteSynced`. Der Retry muss denselben lokalen Scope mitgeben.
    @Test func aNewEngineRetryAfterFailedLocalMarkerWriteStaysLocal() async throws {
        let env = try ResetTestEnvironment()
        try env.seed()
        let eraser = RecordingStoreEraser()
        let failingStore = MarkerWriteFailingStore(
            error: NSError(domain: NSCocoaErrorDomain, code: 4, userInfo: nil)
        )
        let first = AppResetEngine(
            stateStore: failingStore,
            container: env.container,
            files: env.fileCleaner,
            keychain: env.keychain,
            userDefaults: PersistentDomainReset(defaults: env.defaults, domainName: env.domainName),
            participants: [env.participant],
            runLock: env.runLock,
            storeEraser: eraser
        )

        await #expect(throws: AppResetError.markerWriteFailed(domain: NSCocoaErrorDomain, code: 4)) {
            try await ActivityQuiesce.$current.withValue(env.quiesce) {
                try await first.run(scope: .ownLocal)
            }
        }
        #expect(try env.syncedCount() > 0)
        #expect(eraser.count == 0)

        try await ActivityQuiesce.$current.withValue(env.quiesce) {
            try await env.makeEngine(storeEraser: eraser).run(scope: .ownLocal)
        }

        #expect(try env.syncedCount() > 0)
        #expect(try env.resetSignalCount() == 0)
        #expect(env.keychain.count == 0)
        #expect(env.keychain.localCount == 1)
        #expect(eraser.count == 1)
    }
}
