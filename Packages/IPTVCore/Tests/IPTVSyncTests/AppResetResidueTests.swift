import Foundation
import SwiftData
import Testing
import IPTVModels
@testable import IPTVSync

/// Nachbedingung des Nachfegens: nicht nur Tabellen, sondern alle vier Speicher.
@Suite struct AppResetResidueTests {
    @Test func sweepFailsWhenFilesRemainAfterBothPasses() async throws {
        let env = try ResetTestEnvironment()
        try env.seed()
        await ActivityQuiesce.$current.withValue(env.quiesce) {
            await #expect(throws: AppResetError.keinFortschritt(verbleibend: 1)) {
                try await env.makeEngine(files: StickyFileCleaner()).run()
            }
        }
        #expect(env.stateStore.load().isRunning)
        #expect(env.stateStore.load().failedStep == .sweep)
        #expect(!env.quiesce.mayStart())
    }

    @Test func sweepFailsWhenKeychainItemsRemainAfterBothPasses() async throws {
        let env = try ResetTestEnvironment()
        try env.seed()
        await ActivityQuiesce.$current.withValue(env.quiesce) {
            await #expect(throws: AppResetError.keinFortschritt(verbleibend: 1)) {
                try await env.makeEngine(keychain: StickyKeychainCleaner()).run()
            }
        }
        #expect(env.stateStore.load().isRunning)
        #expect(env.stateStore.load().failedStep == .sweep)
        #expect(!env.quiesce.mayStart())
    }

    @Test func aDefaultsKeyWrittenAfterTheFirstSweepIsRemovedBeforeTheMarkerFalls() async throws {
        let env = try ResetTestEnvironment()
        try env.seed()
        try await env.runReset(afterSweepDeletes: { [domain = env.domainName] in
            UserDefaults(suiteName: domain)?.set("nachzuegler", forKey: "appearanceMode")
        })
        #expect(env.defaults.object(forKey: "appearanceMode") == nil)
        #expect(env.stateStore.load() == .idle)
        #expect(env.quiesce.mayStart())
    }

    @Test func directoryResetCountsARecreatedRootAsResidue() throws {
        let root = FileManager.default.temporaryDirectory
            .appending(path: "reset-rest-\(UUID().uuidString)", directoryHint: .isDirectory)
        let marker = FileManager.default.temporaryDirectory
            .appending(path: "reset-rest-marker-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let reset = try DirectoryTreeReset(roots: [root], protectedURL: marker)
        #expect(reset.remainingCount() == 1)
        try reset.removeResetFiles()
        #expect(reset.remainingCount() == 0)
    }
}
