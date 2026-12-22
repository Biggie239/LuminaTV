import Foundation
import SwiftData
import Testing
import IPTVModels
@testable import IPTVSync

/// B-905 PR 5c, A-25: echter Schreiber und Wiederholungseinstieg des lokalen Resets.
extension EPGPendingRecoveryTests {
    // MARK: - Echter Schreiber und Wiederholungseinstieg

    @Test func aRealWriterIsRolledBackByItselfWhileTheResetWaitsForIt() async throws {
        let env = try ResetTestEnvironment()
        let device = try EPGDevice(container: env.container)
        var keychain = LocalKeychainDouble(backend: device.backend)
        let seen = ObservedVersionState()
        keychain.atDeletion = { [store = device.store] in seen.record((try? store.pendingWrites().count) ?? -2) }
        let gate = WriterGate()
        await device.repository.setBeforeRowInsert { gate.hold() }
        let writer = Task { [repository = device.repository, address, quiesce = env.quiesce] in
            try await ActivityQuiesce.$current.withValue(quiesce) { try await repository.create(name: "A", address: address) }
        }
        #expect(gate.waitUntilHeld(), "der Schreiber steht zwischen Fassung und Zeile")
        let pending = try #require(device.store.pendingWrites().first)
        let engine = env.makeEngine(
            keychain: keychain, afterStep: { step in
                // Der Reset hat gesperrt und steht vor dem Schlüsselbundschritt; der Schreiber läuft jetzt weiter.
                if step == .deleteFiles { Task { try? await Task.sleep(for: .milliseconds(150)); gate.letGo() } }
            },
            storeEraser: RecordingStoreEraser(),
            epgRecovery: EPGResetRecovery(container: env.container, addressStore: device.store, patience: .seconds(10))
        )

        try await ActivityQuiesce.$current.withValue(env.quiesce) { try await engine.run(scope: .ownLocal) }

        await #expect(throws: ActivityQuiesced.self) { try await writer.value }
        #expect(device.store.versionState(entryID: pending.entryID, version: pending.version) == .absent, "echter Rückbau")
        #expect(try device.store.pendingWrites().isEmpty)
        #expect(seen.pendingAtDeletion == 0, "bei der lokalen Löschung war der Schreiber schon zurückgerollt: Der Reset hat gewartet")
        #expect(keychain.deletions.count == 1)
    }

    private final class ObservedVersionState: @unchecked Sendable {
        private let lock = NSLock()
        private var count = -1
        var pendingAtDeletion: Int { lock.withLock { count } }
        func record(_ value: Int) { lock.withLock { count = value } }
    }

    @Test func theRetryEntryAfterAFailedMarkerClearHoldsOnAnUnsettledNote() async throws {
        let env = try ResetTestEnvironment()
        let device = try EPGDevice(container: env.container)
        let keychain = LocalKeychainDouble(backend: device.backend)
        let engine = AppResetEngine(
            stateStore: OnceFailingClearStore(), container: env.container, files: env.fileCleaner, keychain: keychain,
            userDefaults: PersistentDomainReset(defaults: env.defaults, domainName: env.domainName),
            participants: [env.participant], runLock: env.runLock, storeEraser: RecordingStoreEraser(),
            epgRecovery: EPGResetRecovery(container: env.container, addressStore: device.store, patience: .milliseconds(100))
        )

        // Erster Lauf: alle Schritte gelingen, nur das Löschen des Zettels scheitert (Wiederholungseinstieg).
        await #expect(throws: AppResetError.self) {
            try await ActivityQuiesce.$current.withValue(env.quiesce) { try await engine.run(scope: .ownLocal) }
        }
        #expect(keychain.deletions.count == 1)

        // Inzwischen entsteht ein ungeklärter Vermerk; die Wiederholung betritt `reassertLocalReset`.
        let entry = UUID(), version = UUID()
        try device.store.markPending(entryID: entry, version: version)
        try device.store.save(entryID: entry, address: address, version: version)
        device.backend.setFailRemovals(true)
        await #expect(throws: AppResetError.self) {
            try await ActivityQuiesce.$current.withValue(env.quiesce) { try await engine.run() }
        }
        #expect(keychain.deletions.count == 1, "die lokale Schlüssellöschung blieb aus")
        #expect(device.store.versionState(entryID: entry, version: version) == .present)
        #expect(try device.store.pendingWrites().count == 1)

        device.backend.setFailRemovals(false)
        try await ActivityQuiesce.$current.withValue(env.quiesce) { try await engine.run() }
        #expect(device.store.versionState(entryID: entry, version: version) == .absent)
        #expect(keychain.deletions.count == 2)
    }
}
