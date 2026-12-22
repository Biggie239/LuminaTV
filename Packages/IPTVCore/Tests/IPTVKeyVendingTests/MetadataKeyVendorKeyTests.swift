import Foundation
@testable import IPTVMetadata
import IPTVSync
import Testing
@testable import IPTVKeyVending

/// Der Zustand des nachgebildeten Dienstes (`KeyTransportSpy.serveLikeTheService`): der Schlüssel, den
/// er gerade ausliefert. Er ändert sich nur, wenn ein Test ihn dreht (`rotate`) — so wie der
/// Betreiber das Secret im Dienst tauscht. **Eine Ablehnungsmeldung der App gibt es nicht** (`/v1`).
struct KeyServiceModel {
    var held: String
}

/// Gemeinsame Bausteine der Schlüssel-Tests (B-902, PR 3).
enum KeyVendorFixtures {
    typealias Spy = VendingTestDoubles.CredentialStoreSpy
    typealias Attest = VendingTestDoubles.AttestationStub

    static let firstKey = "tmdb-test-key-1"
    static let secondKey = "tmdb-test-key-2"
    /// Vierzehn Tage — so viel nennt der Dienst.
    static let freshness: TimeInterval = 1_209_600

    static func isolatedDefaults(_ label: String) throws -> (defaults: UserDefaults, name: String) {
        let name = "\(label).\(UUID().uuidString)"
        return (try #require(UserDefaults(suiteName: name)), name)
    }

    /// Mitschnitt des Protokolls: jede Zeile, die der Abhol-Weg schreibt.
    final class LogRecorder: @unchecked Sendable {
        private let lock = NSLock()
        private var recorded: [String] = []

        var lines: [String] { lock.withLock { recorded } }

        var log: VendingLog {
            VendingLog(
                info: { [self] message in lock.withLock { recorded.append(message) } },
                error: { [self] message in lock.withLock { recorded.append(message) } }
            )
        }
    }

    /// Zählt Aufrufe und liefert vorgegebene Ergebnisse (`/v1`).
    ///
    /// Ohne `serveLikeTheService` antwortet er starr mit dem vorgegebenen Ergebnis. Mit dem Modell
    /// verhält er sich wie der echte Dienst unter `/v1`: Er liefert immer den hinterlegten Schlüssel
    /// aus — auch einen, den TMDB inzwischen entwertet hat — und tauscht ihn nie auf eine Meldung der App.
    actor KeyTransportSpy: KeyVendorTransporting {
        private(set) var challengeCalls = 0
        private(set) var attestCalls = 0
        private(set) var keyCalls = 0
        /// Die Attest-Kennungen, mit denen der Vendor angefragt hat, der Reihe nach (beide Wege).
        private(set) var keyIDs: [String] = []
        /// Alles Textuelle, was der Vendor dem Transport übergeben hat (Kennung, Challenge, Belege als base64).
        private(set) var receivedStrings: [String] = []
        private var service: KeyServiceModel?
        private var assertionError: KeyVendingError?
        var challengeResult: Result<String, any Error> = .success("challenge-1")
        var attestResult: Result<VendedKey, any Error> = .success(
            VendedKey(apiKey: KeyVendorFixtures.firstKey, expiresIn: KeyVendorFixtures.freshness)
        )
        var keyResult: Result<VendedKey, any Error> = .success(
            VendedKey(apiKey: KeyVendorFixtures.firstKey, expiresIn: KeyVendorFixtures.freshness)
        )
        /// Verzögert die Antwort, damit sich ein zweiter Aufruf danebenlegen kann.
        var delay: Duration = .zero

        func setChallengeResult(_ value: Result<String, any Error>) { challengeResult = value }
        func setAttestResult(_ value: Result<VendedKey, any Error>) { attestResult = value }
        func setKeyResult(_ value: Result<VendedKey, any Error>) { keyResult = value }
        func setDelay(_ value: Duration) { delay = value }

        /// Ab jetzt antwortet der Spion wie der Dienst: Er hält `held` und liefert ihn bei jedem Abruf aus.
        func serveLikeTheService(held: String) {
            service = KeyServiceModel(held: held)
        }

        /// Der Betreiber tauscht das Secret im Dienst: Ab dem nächsten Abruf kommt `key`.
        func rotate(to key: String) { service?.held = key }

        /// Ab jetzt weist der Dienst jede Assertion mit diesem Fehler ab — etwa `untrusted`, weil er die
        /// Installation nicht mehr kennt. Die Bescheinigung (`attest`) bleibt möglich.
        func rejectAssertions(with error: KeyVendingError?) { assertionError = error }

        private func answer(fallback: Result<VendedKey, any Error>) throws -> VendedKey {
            guard let model = service else { return try fallback.get() }
            return VendedKey(apiKey: model.held, expiresIn: KeyVendorFixtures.freshness)
        }

        /// Beide Wege liefern ab jetzt denselben Schlüssel.
        func vend(_ key: String, expiresIn: TimeInterval = KeyVendorFixtures.freshness) {
            attestResult = .success(VendedKey(apiKey: key, expiresIn: expiresIn))
            keyResult = .success(VendedKey(apiKey: key, expiresIn: expiresIn))
        }

        /// Beide Wege scheitern ab jetzt mit demselben Fehler.
        func fail(_ error: any Error) {
            attestResult = .failure(error)
            keyResult = .failure(error)
        }

        func challenge() async throws -> String {
            challengeCalls += 1
            if delay != .zero { try? await Task.sleep(for: delay) }
            return try challengeResult.get()
        }

        func attest(keyID: String, challenge: String, attestation: Data) async throws -> VendedKey {
            attestCalls += 1
            keyIDs.append(keyID)
            receivedStrings += [keyID, challenge, attestation.base64EncodedString()]
            return try answer(fallback: attestResult)
        }

        func requestKey(keyID: String, challenge: String, assertion: Data) async throws -> VendedKey {
            keyCalls += 1
            keyIDs.append(keyID)
            receivedStrings += [keyID, challenge, assertion.base64EncodedString()]
            if let assertionError { throw assertionError }
            return try answer(fallback: keyResult)
        }
    }

    static func makeVendor(
        transport: KeyTransportSpy,
        attestation: Attest = Attest(),
        store: Spy,
        defaults: UserDefaults,
        now: @escaping @Sendable () -> Date = Date.init,
        log: VendingLog = VendingLog(info: { _ in }, error: { _ in })
    ) -> MetadataKeyVendor {
        MetadataKeyVendor(
            kind: .tmdb(transport: transport, store: store, log: log),
            attestation: attestation,
            defaults: DefaultsBox(defaults),
            now: now
        )
    }
}

/// Der Abhol-Weg für den TMDB-Schlüssel (`/v1`).
@Suite struct MetadataKeyVendorKeyTests {
    typealias Fixtures = KeyVendorFixtures
    typealias Transport = KeyVendorFixtures.KeyTransportSpy

    // MARK: - Der gute Fall

    @Test func firstRunAttestsAndStoresTheKey() async throws {
        let isolated = try Fixtures.isolatedDefaults("MetadataKeyVendorKeyTests")
        defer { isolated.defaults.removePersistentDomain(forName: isolated.name) }
        let store = Fixtures.Spy()
        let transport = Transport()

        await Fixtures.makeVendor(transport: transport, store: store, defaults: isolated.defaults).refreshIfNeeded()

        #expect(TMDBKeyConfiguration.vendedKey(store: store) == Fixtures.firstKey)
        #expect(await transport.attestCalls == 1)
        #expect(await transport.keyCalls == 0)
        let state = VendedKeyState.load(from: isolated.defaults, keys: .tmdb)
        #expect(state.attestKeyID == "attest-key-1")
        #expect(state.expiresIn == Fixtures.freshness)
        #expect(state.fetchedAt != nil)
    }

    /// Ein von 1.1 auf 1.2 aktualisiertes Gerät hat seine Kennung schon beim Dienst: Es nimmt den
    /// kurzen Weg und bescheinigt sich nicht neu. Und die Sperre bleibt an genau dieser Kennung.
    @Test func anInstallationFromVersion11KeepsItsIdentity() async throws {
        let isolated = try Fixtures.isolatedDefaults("MetadataKeyVendorKeyTests")
        defer { isolated.defaults.removePersistentDomain(forName: isolated.name) }
        let transport = Transport()
        VendedKeyState(attestKeyID: "kennung-aus-1.1").save(to: isolated.defaults)

        await Fixtures.makeVendor(transport: transport, store: Fixtures.Spy(), defaults: isolated.defaults)
            .refreshIfNeeded()

        #expect(await transport.keyCalls == 1, "Assertion statt neuer Bescheinigung")
        #expect(await transport.attestCalls == 0)
        #expect(VendedKeyState.load(from: isolated.defaults).attestKeyID == "kennung-aus-1.1")
        // Version 1.1 hat die Kennung unter genau diesem Schlüssel abgelegt; ein neuer Name ließe jedes
        // aktualisierte Gerät sich ohne Not neu bescheinigen.
        #expect(isolated.defaults.string(forKey: "tmdbVendAttestKeyID") == "kennung-aus-1.1")
    }

    /// **Invariante I4:** Der Vendor benutzt genau die Attest-Kennung `tmdbVendAttestKeyID` — beim ersten
    /// Mal abgelegt, danach für jede Assertion verwendet. Ein zweiter Name oder ein zweiter Weg ließe den
    /// Dienst den Zähler der Assertionen nicht mehr als steigend sehen und das Gerät als `untrusted` einstufen.
    @Test func theVendorUsesExactlyTheAttestKeyIDOfTheInstallation() async throws {
        let isolated = try Fixtures.isolatedDefaults("MetadataKeyVendorKeyTests")
        defer { isolated.defaults.removePersistentDomain(forName: isolated.name) }
        let transport = Transport()
        let uhr = MutableClock()
        let vendor = Fixtures.makeVendor(
            transport: transport, store: Fixtures.Spy(), defaults: isolated.defaults, now: { uhr.value }
        )

        await vendor.refreshIfNeeded()
        #expect(isolated.defaults.string(forKey: "tmdbVendAttestKeyID") == "attest-key-1", "neu abgelegt unter dem alten Namen")
        #expect(VendedKeyState.attestKeyIDDefaultsKey == "tmdbVendAttestKeyID")
        #expect(VendedKeyState.Keys.tmdb.attestKeyID == "tmdbVendAttestKeyID")

        uhr.advance(by: Fixtures.freshness)
        await vendor.refreshIfNeeded()

        #expect(await transport.keyCalls == 1, "die Erneuerung läuft über die Assertion")
        #expect(await transport.keyIDs == ["attest-key-1", "attest-key-1"], "beide Wege nennen dieselbe Kennung")
    }

    /// Der Schlüssel landet im neuen gerätelokalen Platz — nie im 1.1-Platz und nie im Nutzerplatz.
    @Test func theKeyIsStoredInTheNewSlotOnly() async throws {
        let isolated = try Fixtures.isolatedDefaults("MetadataKeyVendorKeyTests")
        defer { isolated.defaults.removePersistentDomain(forName: isolated.name) }
        let store = Fixtures.Spy()

        await Fixtures.makeVendor(transport: Transport(), store: store, defaults: isolated.defaults).refreshIfNeeded()

        let stored = try store.load(credentialRef: TMDBKeyConfiguration.vendedKeyRef)
        #expect(String(data: stored, encoding: .utf8) == Fixtures.firstKey)
        #expect((try? store.load(credentialRef: TMDBKeyConfiguration.legacyVendedKeyRef)) == nil)
        #expect((try? store.load(credentialRef: LegacyTMDBKeychain.credentialRef)) == nil)
    }

    /// Die Zustandsnamen des Abholwegs: Attest-Kennung bleibt, Zeitstempel und Frische tragen neue Namen.
    @Test func theStateIsKeptUnderTheNewNamesAndTheOldAttestKeyID() async throws {
        let isolated = try Fixtures.isolatedDefaults("MetadataKeyVendorKeyTests")
        defer { isolated.defaults.removePersistentDomain(forName: isolated.name) }

        await Fixtures.makeVendor(transport: Transport(), store: Fixtures.Spy(), defaults: isolated.defaults)
            .refreshIfNeeded()

        #expect(isolated.defaults.object(forKey: "tmdbKeyVendFetchedAt") != nil)
        #expect(isolated.defaults.double(forKey: "tmdbKeyVendExpiresIn") == Fixtures.freshness)
        #expect(isolated.defaults.object(forKey: "tmdbVendFetchedAt") == nil, "der 1.1-Name bleibt unberührt")
        #expect(isolated.defaults.object(forKey: "tmdbVendExpiresIn") == nil)
    }

    @Test func aStillFreshKeyIsNotFetchedAgain() async throws {
        let isolated = try Fixtures.isolatedDefaults("MetadataKeyVendorKeyTests")
        defer { isolated.defaults.removePersistentDomain(forName: isolated.name) }
        let transport = Transport()
        let vendor = Fixtures.makeVendor(transport: transport, store: Fixtures.Spy(), defaults: isolated.defaults)

        await vendor.refreshIfNeeded()
        await vendor.refreshIfNeeded()
        await vendor.refreshIfNeeded()

        #expect(await transport.attestCalls == 1)
        #expect(await transport.challengeCalls == 1)
    }

    // MARK: - Ablauf und Erneuerung

    /// Erneuert wird genau dann, wenn `expiresIn` verstrichen ist — nicht früher (kein Lärm für den
    /// Dienst), nicht später (der Schlüssel selbst hält länger, die Frische ist der Abholrhythmus).
    @Test func theKeyIsRenewedExactlyWhenExpiresInHasElapsed() async throws {
        let isolated = try Fixtures.isolatedDefaults("MetadataKeyVendorKeyTests")
        defer { isolated.defaults.removePersistentDomain(forName: isolated.name) }
        let store = Fixtures.Spy()
        let transport = Transport()
        let uhr = MutableClock()
        let vendor = Fixtures.makeVendor(
            transport: transport, store: store, defaults: isolated.defaults, now: { uhr.value }
        )
        await vendor.refreshIfNeeded()
        #expect(await transport.challengeCalls == 1)
        await transport.vend(Fixtures.secondKey)

        uhr.advance(by: Fixtures.freshness - 1)
        await vendor.refreshIfNeeded()
        #expect(await transport.challengeCalls == 1, "eine Sekunde vorher: noch frisch")
        #expect(TMDBKeyConfiguration.vendedKey(store: store) == Fixtures.firstKey)

        uhr.advance(by: 1)
        await vendor.refreshIfNeeded()
        #expect(await transport.challengeCalls == 2, "genau bei expiresIn: erneuern")
        #expect(TMDBKeyConfiguration.vendedKey(store: store) == Fixtures.secondKey, "das neue ersetzt das alte")
    }

    @Test func aRenewalRestartsTheFreshnessWindow() async throws {
        let isolated = try Fixtures.isolatedDefaults("MetadataKeyVendorKeyTests")
        defer { isolated.defaults.removePersistentDomain(forName: isolated.name) }
        let transport = Transport()
        let uhr = MutableClock()
        let vendor = Fixtures.makeVendor(
            transport: transport, store: Fixtures.Spy(), defaults: isolated.defaults, now: { uhr.value }
        )
        await vendor.refreshIfNeeded()
        uhr.advance(by: Fixtures.freshness)
        await vendor.refreshIfNeeded()
        #expect(await transport.challengeCalls == 2)

        uhr.advance(by: Fixtures.freshness - 1)
        await vendor.refreshIfNeeded()
        #expect(await transport.challengeCalls == 2, "die Frist laeuft ab der Erneuerung neu")
    }

    /// „Ohne Netz ist ein alter besser als keiner."
    @Test func anOldKeySurvivesAFailedRenewal() async throws {
        let isolated = try Fixtures.isolatedDefaults("MetadataKeyVendorKeyTests")
        defer { isolated.defaults.removePersistentDomain(forName: isolated.name) }
        let store = Fixtures.Spy()
        let transport = Transport()
        let uhr = MutableClock()
        let vendor = Fixtures.makeVendor(
            transport: transport, store: store, defaults: isolated.defaults, now: { uhr.value }
        )
        await vendor.refreshIfNeeded()
        await transport.fail(KeyVendingError.unavailable)

        uhr.advance(by: Fixtures.freshness + 1)
        await vendor.refreshIfNeeded()

        #expect(await transport.keyCalls == 1, "die Erneuerung wurde versucht")
        #expect(TMDBKeyConfiguration.vendedKey(store: store) == Fixtures.firstKey, "und das alte blieb liegen")
    }

    @Test func aClockSetBackForcesARenewal() async throws {
        let isolated = try Fixtures.isolatedDefaults("MetadataKeyVendorKeyTests")
        defer { isolated.defaults.removePersistentDomain(forName: isolated.name) }
        let transport = Transport()
        let uhr = MutableClock()
        let vendor = Fixtures.makeVendor(
            transport: transport, store: Fixtures.Spy(), defaults: isolated.defaults, now: { uhr.value }
        )
        await vendor.refreshIfNeeded()

        uhr.advance(by: -86_400)
        await vendor.refreshIfNeeded()

        #expect(await transport.challengeCalls == 2, "ein Zeitstempel in der Zukunft ist nie 'noch frisch'")
    }

    @Test func aMissingKeyIsFetchedEvenWhileTheStateSaysFresh() async throws {
        let isolated = try Fixtures.isolatedDefaults("MetadataKeyVendorKeyTests")
        defer { isolated.defaults.removePersistentDomain(forName: isolated.name) }
        let store = Fixtures.Spy()
        let transport = Transport()
        let vendor = Fixtures.makeVendor(transport: transport, store: store, defaults: isolated.defaults)
        await vendor.refreshIfNeeded()
        TMDBKeyConfiguration.removeVendedKey(store: store)

        await vendor.refreshIfNeeded()

        #expect(await transport.challengeCalls == 2)
        #expect(TMDBKeyConfiguration.vendedKey(store: store) == Fixtures.firstKey)
    }

    // MARK: - 401-Erholung und Abdruck-Abgleich

    /// Unter `/v1` meldet die App nichts: Der Betreiber tauscht das Secret im Dienst (`rotate`), und die App
    /// holt es sich, sobald TMDB den alten Schlüssel zurückgewiesen hat. Der Vendor merkt sich den
    /// Abdruck des abgelehnten, gibt ihn aber nie an den Transport weiter.
    @Test func aRejectionForTheCurrentKeyFetchesAFreshOne() async throws {
        let isolated = try Fixtures.isolatedDefaults("MetadataKeyVendorKeyTests")
        defer { isolated.defaults.removePersistentDomain(forName: isolated.name) }
        let store = Fixtures.Spy()
        let transport = Transport()
        await transport.serveLikeTheService(held: Fixtures.firstKey)
        let vendor = Fixtures.makeVendor(transport: transport, store: store, defaults: isolated.defaults)
        await vendor.refreshIfNeeded()
        // So kommt der Abdruck im Betrieb zum Aufrufer: zusammen mit dem Schlüssel aus der Ablage.
        let resolved = try #require(TMDBKeyConfiguration.resolvedKey(store: store))
        #expect(resolved.apiKey == Fixtures.firstKey)
        await transport.rotate(to: Fixtures.secondKey)

        await vendor.discardAndRefresh(matching: resolved.fingerprint)

        #expect(TMDBKeyConfiguration.vendedKey(store: store) == Fixtures.secondKey)
        #expect(await transport.challengeCalls == 2)
        let received = await transport.receivedStrings
        #expect(!received.contains { $0.contains(resolved.fingerprint) }, "der Abdruck bleibt beim Vendor")
    }

    /// Mehrere mit dem alten Schlüssel gestartete Anfragen laufen nacheinander in den 401. Die erste tauscht —
    /// jede weitere darf den frischen Schlüssel **nicht** wieder wegwerfen.
    @Test func staleRejectionsDoNotDiscardAFreshKey() async throws {
        let isolated = try Fixtures.isolatedDefaults("MetadataKeyVendorKeyTests")
        defer { isolated.defaults.removePersistentDomain(forName: isolated.name) }
        let store = Fixtures.Spy()
        let transport = Transport()
        await transport.serveLikeTheService(held: Fixtures.firstKey)
        let vendor = Fixtures.makeVendor(transport: transport, store: store, defaults: isolated.defaults)
        await vendor.refreshIfNeeded()
        let alterAbdruck = try #require(TMDBKeyConfiguration.resolvedKey(store: store)).fingerprint
        await transport.rotate(to: Fixtures.secondKey)

        await vendor.discardAndRefresh(matching: alterAbdruck)
        #expect(TMDBKeyConfiguration.vendedKey(store: store) == Fixtures.secondKey)
        let aufrufeNachDerErsten = await transport.challengeCalls

        await vendor.discardAndRefresh(matching: alterAbdruck)
        await vendor.discardAndRefresh(matching: alterAbdruck)

        #expect(TMDBKeyConfiguration.vendedKey(store: store) == Fixtures.secondKey, "der frische Schluessel ueberlebt")
        #expect(await transport.challengeCalls == aufrufeNachDerErsten, "und niemand fragt erneut an")
    }

    @Test func aRejectionWithoutAnyStoredKeyDoesNothing() async throws {
        let isolated = try Fixtures.isolatedDefaults("MetadataKeyVendorKeyTests")
        defer { isolated.defaults.removePersistentDomain(forName: isolated.name) }
        let transport = Transport()
        let vendor = Fixtures.makeVendor(transport: transport, store: Fixtures.Spy(), defaults: isolated.defaults)

        await vendor.discardAndRefresh(matching: TMDBKeyConfiguration.fingerprint(of: "irgendein-schluessel"))

        #expect(await transport.challengeCalls == 0)
    }

    /// Der eigentliche Fall hinter dem 401: Der Schlüssel ist zu alt, die Erneuerung scheiterte schon einmal
    /// und läuft in der Wiederholungspause. Die Ablehnung muss die Erholung trotzdem **sofort**
    /// anstoßen — sonst bliebe die App bis zum Ende der Pause ohne Poster.
    @Test func aRejectionRecoversAtOnceEvenInsideARetryPause() async throws {
        let isolated = try Fixtures.isolatedDefaults("MetadataKeyVendorKeyTests")
        defer { isolated.defaults.removePersistentDomain(forName: isolated.name) }
        let store = Fixtures.Spy()
        let transport = Transport()
        let uhr = MutableClock()
        let vendor = Fixtures.makeVendor(
            transport: transport, store: store, defaults: isolated.defaults, now: { uhr.value }
        )
        await vendor.refreshIfNeeded()
        await transport.fail(KeyVendingError.unavailable)
        uhr.advance(by: Fixtures.freshness)
        await vendor.refreshIfNeeded() // scheitert, Pause von 30 s beginnt
        await vendor.refreshIfNeeded() // innerhalb der Pause: kein Versuch
        let beforeRecovery = await transport.keyCalls
        let abdruck = try #require(TMDBKeyConfiguration.resolvedKey(store: store)).fingerprint
        await transport.vend(Fixtures.secondKey)

        await vendor.discardAndRefresh(matching: abdruck)

        #expect(await transport.keyCalls == beforeRecovery + 1, "die Erholung laeuft trotz Pause")
        #expect(TMDBKeyConfiguration.vendedKey(store: store) == Fixtures.secondKey)
    }

    // MARK: - Gleichzeitige Anlässe

    @Test func concurrentCallsShareOneFetch() async throws {
        let isolated = try Fixtures.isolatedDefaults("MetadataKeyVendorKeyTests")
        defer { isolated.defaults.removePersistentDomain(forName: isolated.name) }
        let transport = Transport()
        await transport.setDelay(.milliseconds(50))
        let vendor = Fixtures.makeVendor(transport: transport, store: Fixtures.Spy(), defaults: isolated.defaults)

        await withTaskGroup(of: Void.self) { group in
            for _ in 0..<8 { group.addTask { await vendor.refreshIfNeeded() } }
        }

        #expect(await transport.challengeCalls == 1, "acht Anlaesse, ein Abruf")
    }
}
