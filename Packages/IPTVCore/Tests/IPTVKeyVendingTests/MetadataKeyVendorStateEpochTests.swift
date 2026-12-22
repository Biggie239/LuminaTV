import Foundation
import IPTVMetadata
import IPTVModels
import IPTVSync
import Testing
@testable import IPTVKeyVending

private final class Armed: @unchecked Sendable {
    private let lock = NSLock()
    private var armed = false
    func arm() { lock.withLock { armed = true } }
    /// Gibt `true` genau einmal zurück, nachdem `arm()` gerufen wurde.
    func take() -> Bool { lock.withLock { let was = armed; armed = false; return was } }
}

/// Der flüchtige Zustand des Vendors (Halt, Pause, Zähler, Abdruck) gehört zu der
/// Epoche, in der er entstand. Ein Reset danach macht ihn ungültig — gleich, ob er vor oder nach der
/// Prüfung `isCurrentRun` eintrifft.
@Suite struct MetadataKeyVendorStateEpochTests {
    private struct Setup {
        let isolated: (defaults: UserDefaults, name: String)
        let store: KeyVendorFixtures.Spy
        let quiesce: ActivityQuiesce
        let clock: MutableClock
        let vendor: MetadataKeyVendor
    }

    /// `trigger`: Sobald scharf gestellt, wechselt die Epoche **im ersten Schritt nach der Prüfung des
    /// Ergebnisses** — entweder beim Setzen der Pause (`now`) oder beim Melden des Halts (`guardedWrite`).
    private func makeSetup(
        transport: any KeyVendorTransporting, trigger: Armed = Armed(), attestKeyID: String? = nil
    ) throws -> Setup {
        let isolated = try KeyVendorFixtures.isolatedDefaults("MetadataKeyVendorStateEpochTests")
        if let attestKeyID { VendedKeyState(attestKeyID: attestKeyID).save(to: isolated.defaults) }
        let store = KeyVendorFixtures.Spy()
        let quiesce = ActivityQuiesce()
        let clock = MutableClock()
        let vendor = MetadataKeyVendor(
            kind: .tmdb(transport: transport, store: store),
            attestation: KeyVendorFixtures.Attest(),
            defaults: DefaultsBox(isolated.defaults),
            now: {
                if trigger.take() { quiesce.engage(); quiesce.release() }
                return clock.value
            },
            isAllowed: { quiesce.mayStart() },
            resetEpoch: { quiesce.epoch },
            guardedWrite: { epoch, body in
                if trigger.take() { quiesce.engage(); quiesce.release() }
                return try quiesce.performGuardedWrite(sinceEpoch: epoch, body)
            }
        )
        return Setup(isolated: isolated, store: store, quiesce: quiesce, clock: clock, vendor: vendor)
    }

    // MARK: - a) Zustand vor dem Reset, Reset danach

    @Test(arguments: [KeyVendingError.blocked, .unsupported, .unavailable, .throttled, .untrusted])
    func stateSetBeforeAResetIsGoneAfterIt(_ error: KeyVendingError) async throws {
        let transport = TriggeringTransport()
        let setup = try makeSetup(transport: transport)
        defer { setup.isolated.defaults.removePersistentDomain(forName: setup.isolated.name) }
        await transport.fireOnce(at: .challenge, failing: error) {}

        await setup.vendor.refreshIfNeeded() // Halt beziehungsweise Pause entstehen in dieser Epoche
        let quiesce = setup.quiesce
        quiesce.engage()
        quiesce.release()

        #expect(await setup.vendor.haltedReason == nil, "kein Halt aus einer früheren Epoche")
        await setup.vendor.refreshIfNeeded()
        #expect(await transport.challengeCalls == 2, "der nächste Abruf lief sofort: keine Pause, kein Halt")
        #expect(TMDBKeyConfiguration.vendedKey(store: setup.store) == KeyVendorFixtures.firstKey)
    }

    /// Das Ergebnis besteht `isCurrentRun`, und **erst danach** wechselt die Epoche (beim Setzen der
    /// Pause beziehungsweise beim Melden des Halts). Gelesen wird der Zustand erst nach dem Wechsel.
    @Test(arguments: [KeyVendingError.blocked, .unsupported, .unavailable, .throttled, .untrusted])
    func aResetRightAfterTheCurrencyCheckStillInvalidatesTheState(_ error: KeyVendingError) async throws {
        let transport = TriggeringTransport()
        let trigger = Armed()
        let setup = try makeSetup(transport: transport, trigger: trigger)
        defer { setup.isolated.defaults.removePersistentDomain(forName: setup.isolated.name) }
        await transport.fireOnce(at: .challenge, failing: error) { trigger.arm() }

        await setup.vendor.refreshIfNeeded()

        #expect(await setup.vendor.haltedReason == nil, "Halt oder Pause trugen die alte Epoche")
        await setup.vendor.refreshIfNeeded()
        #expect(await transport.challengeCalls == 2, "der nächste Abruf lief sofort")
        #expect(TMDBKeyConfiguration.vendedKey(store: setup.store) == KeyVendorFixtures.firstKey)
    }

    /// Gegenprobe: Ohne Reset bleibt der Halt bestehen und die Pause hält.
    @Test func withoutAResetTheHaltAndThePauseStay() async throws {
        let transport = TriggeringTransport()
        let setup = try makeSetup(transport: transport)
        defer { setup.isolated.defaults.removePersistentDomain(forName: setup.isolated.name) }
        await transport.fireOnce(at: .challenge, failing: KeyVendingError.blocked) {}

        await setup.vendor.refreshIfNeeded()
        await setup.vendor.refreshIfNeeded()

        #expect(await setup.vendor.haltedReason == .blocked)
        #expect(await transport.challengeCalls == 1)
    }

    // MARK: - b) Abgelehntes Geheimnis kehrt zurück, dann Reset

    @Test func aRejectedKeyPauseAndFingerprintAreForgottenAfterAReset() async throws {
        let spy = KeyVendorFixtures.KeyTransportSpy()
        await spy.serveLikeTheService(held: KeyVendorFixtures.firstKey)
        let setup = try makeSetup(transport: spy)
        defer { setup.isolated.defaults.removePersistentDomain(forName: setup.isolated.name) }
        await setup.vendor.refreshIfNeeded()
        let abdruck = TMDBKeyConfiguration.fingerprint(of: KeyVendorFixtures.firstKey)
        await setup.vendor.discardAndRefresh(matching: abdruck) // derselbe Schlüssel kommt zurück: Pause
        #expect(TMDBKeyConfiguration.vendedKey(store: setup.store) == nil)
        let calls = await spy.challengeCalls

        setup.quiesce.engage()
        setup.quiesce.release()
        await setup.vendor.refreshIfNeeded() // ohne Uhr vorzustellen

        #expect(await spy.challengeCalls == calls + 1, "die Pause gilt nicht mehr")
        #expect(
            TMDBKeyConfiguration.vendedKey(store: setup.store) == KeyVendorFixtures.firstKey,
            "derselbe Schlüssel wird normal abgelegt — der Abdruck ist vergessen"
        )
    }

    // MARK: - c) Das Tor schließt sich zwischen Abgleich und Verwerfen

    /// Deterministisch hergestellt: Der Schreib-Trichter des Tests setzt die Sperre **vor** dem Verwerfen,
    /// also nach dem Abgleich (`kind.stored()`) und vor dem Schreibblock. Der Block läuft nicht, und es
    /// wird kein Abdruck gemerkt: Ein später unverändert gelieferter Schlüssel wird normal abgelegt.
    @Test func noFingerprintIsRememberedWhenTheGateClosesBetweenMatchAndDiscard() async throws {
        let spy = KeyVendorFixtures.KeyTransportSpy()
        await spy.serveLikeTheService(held: KeyVendorFixtures.firstKey)
        let trigger = Armed()
        let setup = try makeSetup(transport: spy, trigger: trigger)
        defer { setup.isolated.defaults.removePersistentDomain(forName: setup.isolated.name) }
        await setup.vendor.refreshIfNeeded()
        let abdruck = TMDBKeyConfiguration.fingerprint(of: KeyVendorFixtures.firstKey)

        trigger.arm()
        await setup.vendor.discardAndRefresh(matching: abdruck)

        #expect(TMDBKeyConfiguration.vendedKey(store: setup.store) == KeyVendorFixtures.firstKey, "nichts verworfen")
        setup.clock.advance(by: KeyVendorFixtures.freshness)
        await setup.vendor.refreshIfNeeded()

        let state = VendedKeyState.load(from: setup.isolated.defaults, keys: .tmdb)
        #expect(state.fetchedAt == setup.clock.value, "derselbe Schlüssel gilt als gewöhnlicher Erfolg")
        #expect(TMDBKeyConfiguration.vendedKey(store: setup.store) == KeyVendorFixtures.firstKey)
    }

    // MARK: - Reset zwischen dem Lesen der Epoche und dem Start (R4)

    /// Die Epoche wird im Einstieg **einmal** gelesen und bindet Zustand und Abruf. Beginnt danach — noch
    /// vor dem Start — ein Reset (hier beim ersten `isAllowed`), entwertet sich der Lauf: keine Anfrage,
    /// kein Zustand. Der nächste Einstieg läuft regulär, und sein 403 ist als Halt sichtbar und bleibt es.
    @Test func aResetBetweenReadingTheEpochAndTheStartInvalidatesOnlyThatRun() async throws {
        let isolated = try KeyVendorFixtures.isolatedDefaults("MetadataKeyVendorStateEpochTests")
        defer { isolated.defaults.removePersistentDomain(forName: isolated.name) }
        let transport = TriggeringTransport()
        let store = KeyVendorFixtures.Spy()
        let quiesce = ActivityQuiesce()
        let trigger = Armed()
        trigger.arm()
        let vendor = MetadataKeyVendor(
            kind: .tmdb(transport: transport, store: store),
            attestation: KeyVendorFixtures.Attest(),
            defaults: DefaultsBox(isolated.defaults),
            isAllowed: {
                if trigger.take() { quiesce.engage(); quiesce.release() }
                return quiesce.mayStart()
            },
            resetEpoch: { quiesce.epoch },
            guardedWrite: { epoch, body in try quiesce.performGuardedWrite(sinceEpoch: epoch, body) }
        )
        await transport.fireOnce(at: .challenge, failing: KeyVendingError.blocked) {}

        await vendor.refreshIfNeeded()

        #expect(await transport.challengeCalls == 0, "keine Anfrage")
        #expect(await transport.attestCalls == 0)
        #expect(await transport.keyCalls == 0)
        #expect(await vendor.haltedReason == nil)
        let state = VendedKeyState.load(from: isolated.defaults, keys: .tmdb)
        #expect(state.attestKeyID == nil && state.fetchedAt == nil, "kein Zustand gesetzt")
        #expect(TMDBKeyConfiguration.vendedKey(store: store) == nil)

        await vendor.refreshIfNeeded()

        #expect(await transport.challengeCalls == 1, "der zweite Einstieg läuft regulär")
        #expect(await vendor.haltedReason == .blocked, "der Halt ist sichtbar")
        await vendor.refreshIfNeeded()
        await vendor.refreshIfNeeded()
        #expect(await vendor.haltedReason == .blocked, "und bleibt bestehen")
        #expect(await transport.challengeCalls == 1, "ohne weiteren Abruf")
    }

    /// Gegenprobe: Ein 403 ohne Reset bleibt über mehrere Einstiege als Halt bestehen.
    @Test func aHaltWithoutAResetSurvivesManyEntries() async throws {
        let transport = TriggeringTransport()
        let setup = try makeSetup(transport: transport)
        defer { setup.isolated.defaults.removePersistentDomain(forName: setup.isolated.name) }
        await transport.fireOnce(at: .challenge, failing: KeyVendingError.blocked) {}

        for _ in 0..<5 {
            await setup.vendor.refreshIfNeeded()
            #expect(await setup.vendor.haltedReason == .blocked)
        }

        #expect(await transport.challengeCalls == 1)
    }
}
