import Foundation
import IPTVMetadata
import IPTVSync
import Testing
@testable import IPTVKeyVending

/// Die Fehlerzustände des Schlüssel-Wegs — der Teil, der über das Verhalten der App entscheidet.
/// Backoff und Versuchsgrenze sind dieselben wie in 1.1 und im TheTVDB-Weg (B-822: „bleiben gleich"; B-902: Ablauf unverändert).
@Suite struct MetadataKeyVendorKeyFailureTests {
    typealias Fixtures = KeyVendorFixtures
    typealias Transport = KeyVendorFixtures.KeyTransportSpy

    // MARK: - Backoff

    @Test func theBackoffTableAndTheAttemptLimitStayTheSame() {
        #expect(MetadataKeyVendor.backoff == [30, 120, 480, 1800])
        #expect(MetadataKeyVendor.untrustedAttemptLimit == 3)
    }

    /// Jede Pause der Tabelle, die letzte gilt danach dauerhaft: Eine Sekunde vor dem Ende passiert
    /// nichts, genau am Ende kommt der nächste Versuch.
    @Test func everyPauseOfTheTableHoldsUntilItsLastSecond() async throws {
        let isolated = try Fixtures.isolatedDefaults("MetadataKeyVendorKeyFailureTests")
        defer { isolated.defaults.removePersistentDomain(forName: isolated.name) }
        let transport = Transport()
        await transport.setChallengeResult(.failure(KeyVendingError.unavailable))
        let uhr = MutableClock()
        let vendor = Fixtures.makeVendor(
            transport: transport, store: Fixtures.Spy(), defaults: isolated.defaults, now: { uhr.value }
        )

        var expectedCalls = 0
        for pause in [30.0, 120, 480, 1800, 1800, 1800] {
            await vendor.refreshIfNeeded()
            expectedCalls += 1
            #expect(await transport.challengeCalls == expectedCalls, "Versuch \(expectedCalls)")

            uhr.advance(by: pause - 1)
            await vendor.refreshIfNeeded()
            #expect(await transport.challengeCalls == expectedCalls, "\(pause) s: eine Sekunde vor Ende noch Pause")

            uhr.advance(by: 1)
        }
        await vendor.refreshIfNeeded()
        #expect(await transport.challengeCalls == expectedCalls + 1)
        #expect(await vendor.haltedReason == nil, "voruebergehend heisst nie 'endgueltig'")
    }

    /// „Gesperrt" und „nicht unterstützt" vergehen nicht durch Warten. Weitere Versuche wären reine
    /// Last — für den Dienst und für das Gerät.
    @Test(arguments: [KeyVendingError.blocked, KeyVendingError.unsupported])
    func permanentOutcomesStopFurtherAttempts(_ outcome: KeyVendingError) async throws {
        let isolated = try Fixtures.isolatedDefaults("MetadataKeyVendorKeyFailureTests")
        defer { isolated.defaults.removePersistentDomain(forName: isolated.name) }
        let transport = Transport()
        let attestation = Fixtures.Attest(isSupported: outcome != .unsupported)
        if outcome == .blocked { await transport.setChallengeResult(.failure(KeyVendingError.blocked)) }
        let vendor = Fixtures.makeVendor(
            transport: transport, attestation: attestation, store: Fixtures.Spy(), defaults: isolated.defaults
        )

        await vendor.refreshIfNeeded()
        let nachErstem = await transport.challengeCalls
        await vendor.refreshIfNeeded()
        await vendor.refreshIfNeeded()

        #expect(await transport.challengeCalls == nachErstem, "kein weiterer Versuch")
        #expect(await vendor.haltedReason == outcome)
    }

    @Test(arguments: [KeyVendingError.unavailable, KeyVendingError.throttled, KeyVendingError.untrusted])
    func temporaryOutcomesWaitBeforeRetrying(_ outcome: KeyVendingError) async throws {
        let isolated = try Fixtures.isolatedDefaults("MetadataKeyVendorKeyFailureTests")
        defer { isolated.defaults.removePersistentDomain(forName: isolated.name) }
        let transport = Transport()
        await transport.setChallengeResult(.failure(outcome))
        let uhr = MutableClock()
        let vendor = Fixtures.makeVendor(
            transport: transport, store: Fixtures.Spy(), defaults: isolated.defaults, now: { uhr.value }
        )

        await vendor.refreshIfNeeded()
        await vendor.refreshIfNeeded()
        #expect(await transport.challengeCalls == 1, "sofort nochmal: nein")

        uhr.advance(by: 31)
        await vendor.refreshIfNeeded()
        #expect(await transport.challengeCalls == 2, "nach der Pause: ja")
        #expect(await vendor.haltedReason == nil)
    }

    /// `untrusted` ist kein Netzproblem: Überzeugt der Nachweis dreimal nicht, überzeugt er auch beim
    /// vierten Mal nicht. Danach ist bis zum nächsten Start Ruhe.
    @Test func repeatedUntrustedEventuallyHalts() async throws {
        let isolated = try Fixtures.isolatedDefaults("MetadataKeyVendorKeyFailureTests")
        defer { isolated.defaults.removePersistentDomain(forName: isolated.name) }
        let transport = Transport()
        await transport.setChallengeResult(.failure(KeyVendingError.untrusted))
        let uhr = MutableClock()
        let vendor = Fixtures.makeVendor(
            transport: transport, store: Fixtures.Spy(), defaults: isolated.defaults, now: { uhr.value }
        )

        for _ in 0..<6 {
            await vendor.refreshIfNeeded()
            uhr.advance(by: 2000)
        }

        #expect(await transport.challengeCalls == MetadataKeyVendor.untrustedAttemptLimit)
        #expect(await vendor.haltedReason == .untrusted, "danach ist bis zum naechsten Start Ruhe")
    }

    @Test func repeatedUnavailableKeepsTrying() async throws {
        let isolated = try Fixtures.isolatedDefaults("MetadataKeyVendorKeyFailureTests")
        defer { isolated.defaults.removePersistentDomain(forName: isolated.name) }
        let transport = Transport()
        await transport.setChallengeResult(.failure(KeyVendingError.unavailable))
        let uhr = MutableClock()
        let vendor = Fixtures.makeVendor(
            transport: transport, store: Fixtures.Spy(), defaults: isolated.defaults, now: { uhr.value }
        )

        for _ in 0..<6 {
            await vendor.refreshIfNeeded()
            uhr.advance(by: 2000)
        }

        #expect(await transport.challengeCalls == 6)
        #expect(await vendor.haltedReason == nil)
    }

    /// Kennt der Dienst die Installation nicht mehr, bescheinigt sie sich neu — statt in eine Schleife
    /// zu laufen, die nie gelingen kann.
    @Test func anUnknownInstallationAttestsAgain() async throws {
        let isolated = try Fixtures.isolatedDefaults("MetadataKeyVendorKeyFailureTests")
        defer { isolated.defaults.removePersistentDomain(forName: isolated.name) }
        let store = Fixtures.Spy()
        let transport = Transport()
        await transport.setKeyResult(.failure(KeyVendingError.untrusted))
        VendedKeyState(attestKeyID: "veraltet").save(to: isolated.defaults)

        await Fixtures.makeVendor(transport: transport, store: store, defaults: isolated.defaults).refreshIfNeeded()

        #expect(await transport.keyCalls == 1, "erst der kurze Weg")
        #expect(await transport.attestCalls == 1, "dann die neue Bescheinigung")
        #expect(TMDBKeyConfiguration.vendedKey(store: store) == Fixtures.firstKey)
    }

    // MARK: - Abbruch ist Abbruch (B-612)

    /// Ein abgebrochener Versuch ist kein Fehlschlag: keine Pause, kein Halt, kein Verbrauch der
    /// Versuche. Der nächste Anlass versucht es sofort wieder.
    @Test func aCancelledAttemptStartsNoPauseAndSetsNoHalt() async throws {
        let isolated = try Fixtures.isolatedDefaults("MetadataKeyVendorKeyFailureTests")
        defer { isolated.defaults.removePersistentDomain(forName: isolated.name) }
        let store = Fixtures.Spy()
        let transport = Transport()
        await transport.setChallengeResult(.failure(CancellationError()))
        let vendor = Fixtures.makeVendor(transport: transport, store: store, defaults: isolated.defaults)

        await vendor.refreshIfNeeded()
        await vendor.refreshIfNeeded()
        await vendor.refreshIfNeeded()

        #expect(await transport.challengeCalls == 3, "keine Pause nach einem Abbruch")
        #expect(await vendor.haltedReason == nil)
        #expect(TMDBKeyConfiguration.vendedKey(store: store) == nil)
        #expect(VendedKeyState.load(from: isolated.defaults, keys: .tmdb).fetchedAt == nil, "nichts als 'geholt' vermerkt")
    }

    /// Der Abbruch verbraucht keinen der drei Versuche: Zwei abgelehnte Nachweise, ein Abbruch dazwischen
    /// — der dritte abgelehnte Nachweis ist trotzdem der, der den Halt auslöst, und nicht erst der vierte.
    @Test func aCancellationDoesNotCountAsAnUntrustedAttempt() async throws {
        let isolated = try Fixtures.isolatedDefaults("MetadataKeyVendorKeyFailureTests")
        defer { isolated.defaults.removePersistentDomain(forName: isolated.name) }
        let transport = Transport()
        await transport.setChallengeResult(.failure(KeyVendingError.untrusted))
        let uhr = MutableClock()
        let vendor = Fixtures.makeVendor(
            transport: transport, store: Fixtures.Spy(), defaults: isolated.defaults, now: { uhr.value }
        )

        await vendor.refreshIfNeeded() // abgelehnt 1
        uhr.advance(by: 2000)
        await vendor.refreshIfNeeded() // abgelehnt 2
        uhr.advance(by: 2000)
        await transport.setChallengeResult(.failure(CancellationError()))
        await vendor.refreshIfNeeded() // Abbruch: zaehlt nicht
        await transport.setChallengeResult(.failure(KeyVendingError.untrusted))
        await vendor.refreshIfNeeded() // abgelehnt 3 → Halt, sofort (der Abbruch hat keine Pause gesetzt)

        #expect(await transport.challengeCalls == 4)
        #expect(await vendor.haltedReason == .untrusted)
    }

    // MARK: - Fehler tragen keine Nutzlast

    /// `KeyVendingError` darf nie eine Nutzlast bekommen: Mit einem Fall wie `rejected(String)` könnte
    /// ein Key — oder ein Stück Antwort des Dienstes — in Fehler, Protokoll und Testausgabe geraten.
    @Test(arguments: [
        KeyVendingError.untrusted, .blocked, .unavailable, .throttled, .unsupported,
    ])
    func noErrorCaseCarriesAPayload(_ error: KeyVendingError) {
        // Absichtlich ohne `default`: Kommt ein Fall hinzu, bricht diese Stelle beim Übersetzen und
        // zwingt dazu, ihn hier zu prüfen — statt dass die Liste oben still veraltet.
        switch error {
        case .untrusted, .blocked, .unavailable, .throttled, .unsupported: break
        }
        #expect(Mirror(reflecting: error).children.isEmpty)
        #expect(!String(reflecting: error).contains(Fixtures.firstKey))
    }

    // MARK: - Das Protokoll

    /// Jede Zeile, die der Abhol-Weg in den üblichen und den ungewöhnlichen Verläufen schreibt, bleibt
    /// frei von Schlüssel, Abdruck, Attest-Kennung und Challenge. Der Mitschnitt zeigt, dass wirklich
    /// etwas geschrieben wurde — ein leeres Protokoll bewiese nichts.
    @Test func noLogLineEverContainsASecret() async throws {
        let isolated = try Fixtures.isolatedDefaults("MetadataKeyVendorKeyFailureTests")
        defer { isolated.defaults.removePersistentDomain(forName: isolated.name) }
        let store = Fixtures.Spy()
        let transport = Transport()
        let uhr = MutableClock()
        let recorder = Fixtures.LogRecorder()
        let vendor = Fixtures.makeVendor(
            transport: transport, store: store, defaults: isolated.defaults, now: { uhr.value }, log: recorder.log
        )

        // Erfolg, dann Erneuerung mit neuem Key.
        await vendor.refreshIfNeeded()
        await vendor.refreshIfNeeded()
        let firstFingerprint = TMDBKeyConfiguration.fingerprint(of: Fixtures.firstKey)
        await transport.vend(Fixtures.secondKey)
        uhr.advance(by: Fixtures.freshness)
        await vendor.refreshIfNeeded()
        // Erholung nach 401.
        await transport.vend("tmdb-test-key-3")
        await vendor.discardAndRefresh(matching: TMDBKeyConfiguration.fingerprint(of: Fixtures.secondKey))
        // Fehlerverläufe: vorübergehend, Abbruch, fremder Fehler, abgelehnt bis zum Halt.
        uhr.advance(by: Fixtures.freshness)
        await transport.fail(KeyVendingError.throttled)
        await vendor.refreshIfNeeded()
        uhr.advance(by: 2000)
        await transport.fail(CancellationError())
        await vendor.refreshIfNeeded()
        await transport.fail(URLError(.notConnectedToInternet))
        await vendor.refreshIfNeeded()
        uhr.advance(by: 2000)
        await transport.fail(KeyVendingError.untrusted)
        for _ in 0..<4 {
            await vendor.refreshIfNeeded()
            uhr.advance(by: 2000)
        }

        let lines = recorder.lines
        #expect(lines.count > 10, "der Mitschnitt hat den Ablauf wirklich gesehen")
        #expect(lines.contains { $0.contains("Schluessel abgeholt und abgelegt") })

        let secrets = [
            Fixtures.firstKey, Fixtures.secondKey, "tmdb-test-key-3",
            firstFingerprint, TMDBKeyConfiguration.fingerprint(of: Fixtures.secondKey),
            TMDBKeyConfiguration.fingerprint(of: "tmdb-test-key-3"),
            "attest-key-1", "challenge-1",
        ]
        for line in lines {
            for secret in secrets {
                #expect(!line.contains(secret), "Geheimnis im Protokoll: \(line)")
            }
        }
    }
}
