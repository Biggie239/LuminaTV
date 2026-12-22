import Foundation
import IPTVMetadata
import IPTVModels
import IPTVSync
import Testing
@testable import IPTVKeyVending

/// Schlüsselbund-Ersatz, dessen `save` stehen bleibt, bis der Test es freigibt — „der Schreibblock läuft
/// gerade, und ein Reset beginnt".
private final class BlockingStore: CredentialStoring, @unchecked Sendable {
    let inner = KeyVendorFixtures.Spy()
    let enteredSave = DispatchSemaphore(value: 0)
    let proceed = DispatchSemaphore(value: 0)
    private let lock = NSLock()
    private var blocking = true

    func disarm() { lock.withLock { blocking = false } }

    func save(credentialRef: UUID, secret: Data) throws {
        if lock.withLock({ blocking }) {
            enteredSave.signal()
            _ = proceed.wait(timeout: .now() + 10)
        }
        try inner.save(credentialRef: credentialRef, secret: secret)
    }

    func load(credentialRef: UUID) throws -> Data { try inner.load(credentialRef: credentialRef) }
    func delete(credentialRef: UUID) { inner.delete(credentialRef: credentialRef) }
}

private final class Flag: @unchecked Sendable {
    private let lock = NSLock()
    private var value = false
    var isSet: Bool { lock.withLock { value } }
    func set() { lock.withLock { value = true } }
}

private func onThread(_ work: @escaping @Sendable () -> Void) async {
    await withCheckedContinuation { continuation in
        DispatchQueue.global().async {
            work()
            continuation.resume()
        }
    }
}

/// Prüfung und Schreiben sind gegenüber dem Reset atomar, und Fehler von vor einem
/// Reset zählen nicht.
@Suite struct MetadataKeyVendorGuardedWriteTests {
    // MARK: - b) Reset beginnt, während der Schreibblock läuft

    @Test func anEngageWaitsForTheRunningWriteAndNothingLandsAfterTheDeletion() async throws {
        let isolated = try KeyVendorFixtures.isolatedDefaults("MetadataKeyVendorGuardedWriteTests")
        defer { isolated.defaults.removePersistentDomain(forName: isolated.name) }
        let store = BlockingStore()
        let quiesce = ActivityQuiesce()
        let vendor = MetadataKeyVendor(
            kind: .tmdb(transport: KeyVendorFixtures.KeyTransportSpy(), store: store),
            attestation: KeyVendorFixtures.Attest(),
            defaults: DefaultsBox(isolated.defaults),
            isAllowed: { quiesce.mayStart() },
            resetEpoch: { quiesce.epoch },
            guardedWrite: { epoch, body in try quiesce.performGuardedWrite(sinceEpoch: epoch, body) }
        )
        let refresh = Task { await vendor.refreshIfNeeded() }
        await onThread { _ = store.enteredSave.wait(timeout: .now() + 10) }

        // Der Schreibblock steht jetzt in `save`; der Reset beginnt.
        let engageReturned = Flag()
        let engaging = Task {
            await onThread {
                quiesce.engage()
                engageReturned.set()
            }
        }
        try await Task.sleep(for: .milliseconds(300))
        #expect(!engageReturned.isSet, "engage wartet auf den laufenden Schreibblock")
        #expect(quiesce.blockReason == .resetInProgress, "die Sperre steht schon, neue Blöcke kommen nicht mehr hinein")

        store.proceed.signal()
        await engaging.value
        #expect(engageReturned.isSet)
        // Der Block ist fertig: Schlüssel und Merker stehen vollständig da — und der Reset löscht sie jetzt.
        #expect(TMDBKeyConfiguration.vendedKey(store: store.inner) == KeyVendorFixtures.firstKey)
        store.inner.delete(credentialRef: TMDBKeyConfiguration.vendedKeyRef)
        isolated.defaults.removePersistentDomain(forName: isolated.name)

        await refresh.value
        await vendor.refreshIfNeeded()

        #expect(TMDBKeyConfiguration.vendedKey(store: store.inner) == nil, "nach dem Löschen kam nichts mehr")
        let state = VendedKeyState.load(from: isolated.defaults, keys: .tmdb)
        #expect(state.fetchedAt == nil)
        #expect(state.attestKeyID == nil)
    }

    // MARK: - c) Fehler von vor dem Reset

    @Test(arguments: [KeyVendingError.blocked, .untrusted, .unavailable, .throttled, .unsupported])
    func anErrorFromBeforeTheResetCountsForNothing(_ error: KeyVendingError) async throws {
        let isolated = try KeyVendorFixtures.isolatedDefaults("MetadataKeyVendorGuardedWriteTests")
        defer { isolated.defaults.removePersistentDomain(forName: isolated.name) }
        let transport = TriggeringTransport()
        let quiesce = ActivityQuiesce()
        let store = KeyVendorFixtures.Spy()
        let clock = MutableClock()
        let vendor = MetadataKeyVendor(
            kind: .tmdb(transport: transport, store: store),
            attestation: KeyVendorFixtures.Attest(),
            defaults: DefaultsBox(isolated.defaults),
            now: { clock.value },
            isAllowed: { quiesce.mayStart() },
            resetEpoch: { quiesce.epoch },
            guardedWrite: { epoch, body in try quiesce.performGuardedWrite(sinceEpoch: epoch, body) }
        )
        await transport.fireOnce(at: .challenge, failing: error) { quiesce.engage(); quiesce.release() }

        await vendor.refreshIfNeeded()

        #expect(await vendor.haltedReason == nil, "kein Halt aus einem Ergebnis von vor dem Reset")
        #expect(TMDBKeyConfiguration.noticeGeneration(defaults: isolated.defaults) == 0, "kein Hinweis")
        #expect(KeyVendingNoticeRule.notice(for: await vendor.haltedReason, hasUsableKey: false) == nil)

        // Keine Wiederholungspause: Der nächste Anlass läuft sofort, ohne dass die Uhr vorrückt.
        await vendor.refreshIfNeeded()

        #expect(await transport.challengeCalls == 2, "der nächste Abruf lief sofort")
        #expect(TMDBKeyConfiguration.vendedKey(store: store) == KeyVendorFixtures.firstKey)
    }

    /// Der Fall mit vorhandener Kennung: `untrusted` auf dem kurzen Weg löst sonst die neue
    /// Bescheinigung aus und löscht die Kennung.
    @Test func anUntrustedAnswerFromBeforeTheResetKeepsTheAttestKeyID() async throws {
        let isolated = try KeyVendorFixtures.isolatedDefaults("MetadataKeyVendorGuardedWriteTests")
        defer { isolated.defaults.removePersistentDomain(forName: isolated.name) }
        VendedKeyState(attestKeyID: "attest-key-1").save(to: isolated.defaults)
        let transport = TriggeringTransport()
        let quiesce = ActivityQuiesce()
        let vendor = MetadataKeyVendor(
            kind: .tmdb(transport: transport, store: KeyVendorFixtures.Spy()),
            attestation: KeyVendorFixtures.Attest(),
            defaults: DefaultsBox(isolated.defaults),
            isAllowed: { quiesce.mayStart() },
            resetEpoch: { quiesce.epoch },
            guardedWrite: { epoch, body in try quiesce.performGuardedWrite(sinceEpoch: epoch, body) }
        )
        await transport.fireOnce(at: .key, failing: KeyVendingError.untrusted) { quiesce.engage(); quiesce.release() }

        await vendor.refreshIfNeeded()

        #expect(VendedKeyState.load(from: isolated.defaults, keys: .tmdb).attestKeyID == "attest-key-1")
        #expect(await transport.attestCalls == 0, "keine neue Bescheinigung nach dem Reset")
        #expect(await vendor.haltedReason == nil)
    }
}
