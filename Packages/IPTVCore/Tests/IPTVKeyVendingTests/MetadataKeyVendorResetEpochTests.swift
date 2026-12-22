import Foundation
import IPTVMetadata
import IPTVModels
import IPTVSync
import Testing
@testable import IPTVKeyVending

/// Transport, der an einer wählbaren Stelle **einmal** eine Aktion ausführt, bevor er antwortet — etwa
/// „Sperre setzen und wieder lösen, während der Abruf unterwegs ist".
actor TriggeringTransport: KeyVendorTransporting {
    enum Stage: Sendable { case challenge, attest, key }

    private(set) var challengeCalls = 0
    private(set) var attestCalls = 0
    private(set) var keyCalls = 0
    private struct Trigger {
        let stage: Stage
        let action: @Sendable () -> Void
        let failure: (any Error)?
    }

    private var trigger: Trigger?

    /// `failing`: Nach der Aktion scheitert dieser eine Schritt mit dem Fehler (statt zu antworten) — „ein
    /// 403 von vor dem Reset trifft erst danach ein".
    func fireOnce(at stage: Stage, failing: (any Error)? = nil, _ action: @escaping @Sendable () -> Void) {
        trigger = Trigger(stage: stage, action: action, failure: failing)
    }

    private func fire(_ stage: Stage) throws {
        guard let current = trigger, current.stage == stage else { return }
        trigger = nil
        current.action()
        if let failure = current.failure { throw failure }
    }

    func challenge() async throws -> String {
        challengeCalls += 1
        try fire(.challenge)
        return "challenge-1"
    }

    func attest(keyID: String, challenge: String, attestation: Data) async throws -> VendedKey {
        attestCalls += 1
        try fire(.attest)
        return VendedKey(apiKey: KeyVendorFixtures.firstKey, expiresIn: KeyVendorFixtures.freshness)
    }

    func requestKey(keyID: String, challenge: String, assertion: Data) async throws -> VendedKey {
        keyCalls += 1
        try fire(.key)
        return VendedKey(apiKey: KeyVendorFixtures.firstKey, expiresIn: KeyVendorFixtures.freshness)
    }
}

/// Ein Reset **während** eines laufenden Abrufs darf danach nichts mehr nachtragen lassen —
/// auch wenn die Antwort erst nach der Freigabe eintrifft. Der Vendor wird über den internen Init mit einer
/// **eigenen** `ActivityQuiesce`-Instanz gebaut; `.shared` bleibt unberührt.
@Suite struct MetadataKeyVendorResetEpochTests {
    private struct Setup {
        let isolated: (defaults: UserDefaults, name: String)
        let store: KeyVendorFixtures.Spy
        let transport: TriggeringTransport
        let quiesce: ActivityQuiesce
        let vendor: MetadataKeyVendor
    }

    private func makeSetup(attestKeyID: String? = nil) throws -> Setup {
        let isolated = try KeyVendorFixtures.isolatedDefaults("MetadataKeyVendorResetEpochTests")
        if let attestKeyID { VendedKeyState(attestKeyID: attestKeyID).save(to: isolated.defaults) }
        let store = KeyVendorFixtures.Spy()
        let transport = TriggeringTransport()
        let quiesce = ActivityQuiesce()
        let vendor = MetadataKeyVendor(
            kind: .tmdb(transport: transport, store: store),
            attestation: KeyVendorFixtures.Attest(),
            defaults: DefaultsBox(isolated.defaults),
            isAllowed: { quiesce.mayStart() },
            resetEpoch: { quiesce.epoch },
            guardedWrite: { epoch, body in try quiesce.performGuardedWrite(sinceEpoch: epoch, body) }
        )
        return Setup(isolated: isolated, store: store, transport: transport, quiesce: quiesce, vendor: vendor)
    }

    private func expectNothingWritten(_ setup: Setup, attestKeyID: String? = nil, _ stage: String) {
        let state = VendedKeyState.load(from: setup.isolated.defaults, keys: .tmdb)
        #expect(TMDBKeyConfiguration.vendedKey(store: setup.store) == nil, "\(stage): kein Schlüssel im Store")
        #expect(state.fetchedAt == nil, "\(stage): kein Frischemerker")
        #expect(state.expiresIn == 0, "\(stage): keine Frische")
        #expect(state.attestKeyID == attestKeyID, "\(stage): Attest-Kennung unverändert")
    }

    // MARK: - a) Sperre mittendrin, dann Freigabe, dann trifft die Antwort ein

    /// Sperre und Freigabe fallen **beide** vor die Antwort — `isAllowed` allein sähe nichts mehr; erst die
    /// Epoche verrät den Reset.
    @Test(arguments: [TriggeringTransport.Stage.challenge, .attest])
    func aResetDuringAFirstFetchLeavesNothingBehind(_ stage: TriggeringTransport.Stage) async throws {
        let setup = try makeSetup()
        defer { setup.isolated.defaults.removePersistentDomain(forName: setup.isolated.name) }
        let quiesce = setup.quiesce
        await setup.transport.fireOnce(at: stage) { quiesce.engage(); quiesce.release() }

        await setup.vendor.refreshIfNeeded()

        expectNothingWritten(setup, "\(stage)")
        #expect(await setup.vendor.haltedReason == nil, "ein Abbruch ist kein Halt")
    }

    @Test func aResetDuringTheKeyRequestLeavesNothingBehind() async throws {
        let setup = try makeSetup(attestKeyID: "attest-key-1")
        defer { setup.isolated.defaults.removePersistentDomain(forName: setup.isolated.name) }
        let quiesce = setup.quiesce
        await setup.transport.fireOnce(at: .key) { quiesce.engage(); quiesce.release() }

        await setup.vendor.refreshIfNeeded()

        #expect(await setup.transport.keyCalls == 1, "der Schlüsselabruf lief wirklich")
        expectNothingWritten(setup, attestKeyID: "attest-key-1", "key")
    }

    /// Auch die Sperre allein (ohne Freigabe vor der Antwort) schreibt nichts.
    @Test func aResetStillEngagedWhenTheAnswerArrivesWritesNothing() async throws {
        let setup = try makeSetup(attestKeyID: "attest-key-1")
        defer { setup.isolated.defaults.removePersistentDomain(forName: setup.isolated.name) }
        let quiesce = setup.quiesce
        await setup.transport.fireOnce(at: .key) { quiesce.engage() }

        await setup.vendor.refreshIfNeeded()

        expectNothingWritten(setup, attestKeyID: "attest-key-1", "key")
    }

    /// Der nächste Anlass nach der Freigabe läuft dagegen normal: kein Pausenzustand, kein Halt.
    @Test(arguments: [TriggeringTransport.Stage.challenge, .attest])
    func theNextRefreshAfterTheReleaseRunsNormally(_ stage: TriggeringTransport.Stage) async throws {
        let setup = try makeSetup()
        defer { setup.isolated.defaults.removePersistentDomain(forName: setup.isolated.name) }
        let quiesce = setup.quiesce
        await setup.transport.fireOnce(at: stage) { quiesce.engage(); quiesce.release() }
        await setup.vendor.refreshIfNeeded()

        await setup.vendor.refreshIfNeeded()

        #expect(TMDBKeyConfiguration.vendedKey(store: setup.store) == KeyVendorFixtures.firstKey)
        let state = VendedKeyState.load(from: setup.isolated.defaults, keys: .tmdb)
        #expect(state.fetchedAt != nil)
        #expect(state.attestKeyID == "attest-key-1")
    }

    @Test func theNextRefreshAfterAResetDuringTheKeyRequestRunsNormally() async throws {
        let setup = try makeSetup(attestKeyID: "attest-key-1")
        defer { setup.isolated.defaults.removePersistentDomain(forName: setup.isolated.name) }
        let quiesce = setup.quiesce
        await setup.transport.fireOnce(at: .key) { quiesce.engage(); quiesce.release() }
        await setup.vendor.refreshIfNeeded()

        await setup.vendor.refreshIfNeeded()

        #expect(TMDBKeyConfiguration.vendedKey(store: setup.store) == KeyVendorFixtures.firstKey)
        #expect(VendedKeyState.load(from: setup.isolated.defaults, keys: .tmdb).fetchedAt != nil)
    }

    /// Ein Start, solange gesperrt ist, macht gar keine Anfrage.
    @Test func aStartWhileEngagedMakesNoRequest() async throws {
        let setup = try makeSetup()
        defer { setup.isolated.defaults.removePersistentDomain(forName: setup.isolated.name) }
        setup.quiesce.engage()

        await setup.vendor.refreshIfNeeded()

        #expect(await setup.transport.challengeCalls == 0)
    }

    // MARK: - b) Gegenprobe: ohne Reset unverändert

    @Test func withoutAResetTheFetchIsStoredAsBefore() async throws {
        let setup = try makeSetup()
        defer { setup.isolated.defaults.removePersistentDomain(forName: setup.isolated.name) }

        await setup.vendor.refreshIfNeeded()

        #expect(TMDBKeyConfiguration.vendedKey(store: setup.store) == KeyVendorFixtures.firstKey)
        let state = VendedKeyState.load(from: setup.isolated.defaults, keys: .tmdb)
        #expect(state.fetchedAt != nil)
        #expect(state.attestKeyID == "attest-key-1")
        #expect(state.expiresIn == KeyVendorFixtures.freshness)
    }

    /// Eine **frühere** Sperre (vor dem Start des Abrufs) ändert die Epoche, aber der Abruf merkt sie sich
    /// beim Start — kein Fehlalarm für spätere, unberührte Läufe.
    @Test func aResetBeforeTheStartDoesNotSpoilLaterRuns() async throws {
        let setup = try makeSetup()
        defer { setup.isolated.defaults.removePersistentDomain(forName: setup.isolated.name) }
        setup.quiesce.engage()
        setup.quiesce.release()

        await setup.vendor.refreshIfNeeded()

        #expect(TMDBKeyConfiguration.vendedKey(store: setup.store) == KeyVendorFixtures.firstKey)
    }

    // MARK: - c) Verwerfen während einer Sperre

    @Test func discardingWhileEngagedLeavesKeyAndStateAlone() async throws {
        let setup = try makeSetup()
        defer { setup.isolated.defaults.removePersistentDomain(forName: setup.isolated.name) }
        await setup.vendor.refreshIfNeeded()
        let before = VendedKeyState.load(from: setup.isolated.defaults, keys: .tmdb)
        let calls = await setup.transport.challengeCalls
        let abdruck = TMDBKeyConfiguration.fingerprint(of: KeyVendorFixtures.firstKey)
        setup.quiesce.engage()

        await setup.vendor.discardAndRefresh(matching: abdruck)

        #expect(TMDBKeyConfiguration.vendedKey(store: setup.store) == KeyVendorFixtures.firstKey, "Schlüssel bleibt")
        #expect(VendedKeyState.load(from: setup.isolated.defaults, keys: .tmdb) == before, "Merker bleiben")
        #expect(await setup.transport.challengeCalls == calls, "und keine Anfrage")
    }
}
