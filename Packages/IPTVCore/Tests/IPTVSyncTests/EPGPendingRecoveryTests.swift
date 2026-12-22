import Foundation
import SwiftData
import Testing
import IPTVModels
@testable import IPTVSync

/// B-905 PR 5c: die Wiederaufnahme der Anlegevermerke — prozessweites Verzeichnis (A7, Plan §23.2 Lücke 1) und
/// Wiederaufnahme im lokalen Reset (R3-2a, Nutzerentscheid „Reset hält an“, ausgewiesene Ausnahme vom Rückweg §22).
@Suite struct EPGPendingRecoveryTests {
    let address = "https://example.test/guide.xml?key=geheim"

    // MARK: - A-23 andere Instanz schreibt gerade

    /// Hält einen Schreiber (eine Instanz) zwischen Fassung und Zeile an, bis der Test ihn freigibt.
    final class WriterGate: @unchecked Sendable {
        private let entered = DispatchSemaphore(value: 0)
        private let release = DispatchSemaphore(value: 0)
        func hold() {
            entered.signal()
            _ = release.wait(timeout: .now() + 20)
        }
        func waitUntilHeld() -> Bool { entered.wait(timeout: .now() + 10) == .success }
        func letGo() { release.signal() }
    }

    @Test func recoveryNeverTouchesAVersionAnotherInstanceIsWriting() async throws {
        let device = try EPGDevice()
        let other = try device.restarted()
        #expect(device.repository !== other.repository, "zwei Instanzen")
        let gate = WriterGate()
        await device.repository.setBeforeRowInsert { gate.hold() }
        let writer = Task { [repository = device.repository, address] in
            try await repository.create(name: "A", address: address)
        }
        #expect(gate.waitUntilHeld(), "der Schreiber steht zwischen Fassung und Zeile")
        let pending = try #require(device.store.pendingWrites().first)

        let removed = try await other.repository.recoverPendingWrites()

        #expect(removed == 0, "die andere Instanz fasst die Fassung nicht an")
        #expect(device.store.versionState(entryID: pending.entryID, version: pending.version) == .present)
        #expect(try device.store.pendingWrites().count == 1, "der Vermerk bleibt")
        gate.letGo()
        let entry = try await writer.value
        #expect(try device.versions(of: entry) == [pending.version])
        #expect(try device.store.pendingWrites().isEmpty)
        #expect(try await device.repository.address(entryID: entry) == address)
    }

    @Test func theInFlightDirectoryIsEmptyAfterEveryWriter() async throws {
        let device = try EPGDevice()
        let entry = try await device.repository.create(name: "A", address: address)
        let version = try #require(device.versions(of: entry).first)
        #expect(!EPGInFlightVersions.contains(version))
        await device.repository.setBeforeRowInsert { throw TransportFailure() }
        await #expect(throws: TransportFailure.self) { try await device.repository.setAddress(entryID: entry, address: address + "&2") }
        #expect(try device.store.pendingWrites().isEmpty)
    }

    // MARK: - Nachbedingung: nie einen Vermerk löschen, dessen Fassung noch existiert

    @Test func aMarkerWhoseVersionStillExistsIsNeverCleared() throws {
        let device = try EPGDevice()
        let entry = UUID(), version = UUID()
        try device.store.markPending(entryID: entry, version: version)
        try device.store.save(entryID: entry, address: address, version: version)
        device.backend.setKeepOnRemove(true)

        #expect(throws: EPGPendingRecoveryError.versionStillPresent) {
            try EPGPendingRecovery.recover(addressStore: device.store, container: device.container)
        }

        #expect(device.store.versionState(entryID: entry, version: version) == .present)
        #expect(try device.store.pendingWrites().count == 1, "der Vermerk blieb")
    }

    // MARK: - R3-2a: Wiederaufnahme im lokalen Reset

    /// Wie der echte Schlüsselbundschritt eines lokalen Resets: löscht nur die gerätelokalen Konten (die Vermerke),
    /// nie die synchronisierbaren Fassungen.
    struct LocalKeychainDouble: AppResetKeychainCleaning {
        let backend: MemoryEPGAddressAccounts
        let deletions = ReconcileCallCounter()
        /// Läuft unmittelbar vor der lokalen Löschung (Tests: Was steht dann noch im Schlüsselbund?).
        var atDeletion: (@Sendable () -> Void)?
        func deleteAllCredentials() {}
        func remainingCount() -> Int { 0 }
        func deleteLocalCredentials() {
            atDeletion?()
            deletions.bump()
            backend.removeLocalAccounts()
        }
        func remainingLocalCount() -> Int { 0 }
    }

    struct Crash {
        let device: EPGDevice
        let entry: UUID
        let version: UUID
    }

    func crashedDevice() throws -> Crash {
        let device = try EPGDevice()
        let entry = UUID(), version = UUID()
        try device.store.markPending(entryID: entry, version: version)
        try device.store.save(entryID: entry, address: address, version: version)
        return Crash(device: device, entry: entry, version: version)
    }

    func engine(
        _ env: ResetTestEnvironment, _ device: EPGDevice, keychain: LocalKeychainDouble, patience: Duration = .seconds(2)
    ) -> AppResetEngine {
        env.makeEngine(
            keychain: keychain, storeEraser: RecordingStoreEraser(),
            epgRecovery: EPGResetRecovery(container: env.container, addressStore: device.store, patience: patience)
        )
    }

    @Test func afterACrashAndALocalResetNoVersionWithoutARowRemains() async throws {
        let env = try ResetTestEnvironment()
        let crashed = try crashedDevice()
        let (entry, version) = (crashed.entry, crashed.version)
        let device = try EPGDevice(backend: crashed.device.backend, container: env.container)
        let keychain = LocalKeychainDouble(backend: device.backend)
        // Eine Fassung MIT Zeile bleibt (die synchronisierte Einstellung gehört nicht zum lokalen Reset).
        let kept = try await device.repository.create(name: "Bleibt", address: address)

        try await ActivityQuiesce.$current.withValue(env.quiesce) {
            try await engine(env, device, keychain: keychain).run(scope: .ownLocal)
        }

        #expect(device.store.versionState(entryID: entry, version: version) == .absent, "kein epg.*-Konto ohne Zeile")
        #expect(try device.store.pendingWrites().isEmpty)
        #expect(try device.versions(of: kept).count == 1, "die Fassung mit Zeile bleibt")
        #expect(keychain.deletions.count == 1)
    }

    @Test func withoutThePortAnOrphanedVersionSurvivesTheLocalReset() async throws {
        // Gegenprobe: Ohne den Port bliebe die Fassung verwaist, nur der Vermerk ginge verloren.
        let env = try ResetTestEnvironment()
        let crashed = try crashedDevice()
        let device = try EPGDevice(backend: crashed.device.backend, container: env.container)
        let keychain = LocalKeychainDouble(backend: device.backend)

        try await ActivityQuiesce.$current.withValue(env.quiesce) {
            try await env.makeEngine(keychain: keychain, storeEraser: RecordingStoreEraser()).run(scope: .ownLocal)
        }

        #expect(device.store.versionState(entryID: crashed.entry, version: crashed.version) == .present)
        #expect(try device.store.pendingWrites().isEmpty)
    }

    @Test func aFailingDeletionHoldsTheLocalResetRepeatablyAcrossARestart() async throws {
        let env = try ResetTestEnvironment()
        let crashed = try crashedDevice()
        let device = try EPGDevice(backend: crashed.device.backend, container: env.container)
        let keychain = LocalKeychainDouble(backend: device.backend)
        device.backend.setFailRemovals(true)

        // Löschfehler → der Reset scheitert, am Schritt .deleteLocalKeychain, ohne etwas zu löschen.
        for _ in 0..<2 {
            await #expect(throws: AppResetError.self) {
                try await ActivityQuiesce.$current.withValue(env.quiesce) {
                    try await engine(env, device, keychain: keychain).run(scope: .ownLocal)
                }
            }
            #expect(keychain.deletions.count == 0, "die lokale Löschung lief nicht")
            #expect(try device.store.pendingWrites().count == 1, "der Vermerk blieb")
            #expect(device.store.versionState(entryID: crashed.entry, version: crashed.version) == .present)
            if case .stepFailed(let step, _, _) = env.stateStore.load().lastFailure {
                #expect(step == .deleteLocalKeychain)
            } else {
                Issue.record("erwartet: stepFailed(.deleteLocalKeychain)")
            }
        }

        // Prozessneustart: neue Instanzen auf demselben Schlüsselbund und Zettel; das Löschen gelingt jetzt.
        device.backend.setFailRemovals(false)
        let restarted = try EPGDevice(backend: crashed.device.backend, container: env.container)
        let resumed = try await ActivityQuiesce.$current.withValue(env.quiesce) {
            try await engine(env, restarted, keychain: keychain).resumeIfNeeded()
        }

        #expect(resumed)
        #expect(restarted.store.versionState(entryID: crashed.entry, version: crashed.version) == .absent, "Fassung geprüft")
        #expect(try restarted.store.pendingWrites().isEmpty, "Vermerk geprüft")
        #expect(keychain.deletions.count == 1)
    }

    @Test func anUnreadableKeychainHoldsTheLocalReset() async throws {
        let env = try ResetTestEnvironment()
        let crashed = try crashedDevice()
        let device = try EPGDevice(backend: crashed.device.backend, container: env.container)
        let keychain = LocalKeychainDouble(backend: device.backend)
        device.backend.setFailAccounts(true)

        await #expect(throws: AppResetError.self) {
            try await ActivityQuiesce.$current.withValue(env.quiesce) {
                try await engine(env, device, keychain: keychain).run(scope: .ownLocal)
            }
        }

        #expect(keychain.deletions.count == 0)
        device.backend.setFailAccounts(false)
        #expect(try device.store.pendingWrites().count == 1, "der Vermerk ist unverändert")
    }

    @Test func aWriterThatNeverEndsHoldsTheResetRepeatably() async throws {
        let env = try ResetTestEnvironment()
        let crashed = try crashedDevice()
        let device = try EPGDevice(backend: crashed.device.backend, container: env.container)
        let keychain = LocalKeychainDouble(backend: device.backend)
        EPGInFlightVersions.insert([crashed.version])
        defer { EPGInFlightVersions.remove([crashed.version]) }

        // Der Schreiber läuft über die Geduld hinaus: der Schritt scheitert, nichts wird gelöscht.
        await #expect(throws: AppResetError.self) {
            try await ActivityQuiesce.$current.withValue(env.quiesce) {
                try await engine(env, device, keychain: keychain, patience: .milliseconds(150)).run(scope: .ownLocal)
            }
        }
        #expect(keychain.deletions.count == 0)
        #expect(device.store.versionState(entryID: crashed.entry, version: crashed.version) == .present)
        // Das Auslaufen eines echten Schreibers belegt `aRealWriterIsRolledBackByItselfWhileTheResetWaitsForIt`.
    }

    @Test func theLocalResetRecoveryIgnoresTheReleaseGate() async throws {
        // Ausnahme vom Rückweg (Plan §22): Der Port fragt den Freigabeschalter nie — er kennt ihn gar nicht.
        let env = try ResetTestEnvironment()
        let crashed = try crashedDevice()
        let device = try EPGDevice(backend: crashed.device.backend, container: env.container)
        let cache = ChannelCacheRepository.make(modelContainer: env.container)
        cache.setSourcesGateForTesting(false)
        #expect(!cache.sourcesGateIsOpen)

        try await EPGResetRecovery(container: env.container, addressStore: device.store).recoverPendingEPGWrites()

        #expect(device.store.versionState(entryID: crashed.entry, version: crashed.version) == .absent)
    }
}
