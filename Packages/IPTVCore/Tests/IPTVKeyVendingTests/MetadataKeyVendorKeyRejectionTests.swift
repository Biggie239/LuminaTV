import Foundation
import IPTVMetadata
import IPTVSync
import Testing
@testable import IPTVKeyVending

/// Die Ablehnung eines Schlüssels durch TMDB und der Weg zurück (B-822; B-902).
///
/// Der Dienst liefert unter `/v1` immer den hinterlegten Schlüssel aus — auch einen, den TMDB inzwischen
/// entwertet hat — und kennt **keine** Ablehnungsmeldung der App. Ohne Gegenmaßnahme holte sich die App nach
/// einem 401 denselben abgelehnten Schlüssel zurück, legte ihn erneut ab, und jeder weitere 401 löste eine
/// neue Runde aus. Deshalb merkt sich der Vendor den Abdruck des abgelehnten Schlüssels (nur im Speicher),
/// legt dasselbe Geheimnis nicht wieder ab und wartet. Diese Tests bilden den Dienst nach
/// (`serveLikeTheService`): Er hält einen Schlüssel und tauscht ihn nur, wenn ein Test ihn dreht (`rotate`).
@Suite struct MetadataKeyVendorKeyRejectionTests {
    typealias Fixtures = KeyVendorFixtures
    typealias Transport = KeyVendorFixtures.KeyTransportSpy

    private struct Setup {
        let isolated: (defaults: UserDefaults, name: String)
        let store: Fixtures.Spy
        let transport: Transport
        let clock: MutableClock
        let vendor: MetadataKeyVendor
    }

    /// Ein Vendor gegen einen nachgebildeten Dienst, der `firstKey` hält. Der erste Schlüssel ist schon geholt.
    private func makeSetup(
        log: VendingLog = VendingLog(info: { _ in }, error: { _ in })
    ) async throws -> Setup {
        let isolated = try Fixtures.isolatedDefaults("MetadataKeyVendorKeyRejectionTests")
        let store = Fixtures.Spy()
        let transport = Transport()
        await transport.serveLikeTheService(held: Fixtures.firstKey)
        let clock = MutableClock()
        let vendor = Fixtures.makeVendor(
            transport: transport, store: store, defaults: isolated.defaults, now: { clock.value }, log: log
        )
        await vendor.refreshIfNeeded()
        return Setup(isolated: isolated, store: store, transport: transport, clock: clock, vendor: vendor)
    }

    private func fingerprint(of key: String) -> String { TMDBKeyConfiguration.fingerprint(of: key) }

    // MARK: - Derselbe Schlüssel kommt zurück

    /// Der Dienst hat (noch) nichts Neues und liefert den abgelehnten Schlüssel unverändert. Er ist **keine**
    /// Erholung: nicht ablegen, nicht als frisch verbuchen, Wiederholungspause.
    @Test func aRejectedKeyThatComesBackUnchangedIsNotStoredAndStartsAPause() async throws {
        let setup = try await makeSetup()
        defer { setup.isolated.defaults.removePersistentDomain(forName: setup.isolated.name) }
        let abgelehnt = fingerprint(of: Fixtures.firstKey)
        let anfangs = await setup.transport.challengeCalls

        await setup.vendor.discardAndRefresh(matching: abgelehnt)

        #expect(await setup.transport.challengeCalls == anfangs + 1, "genau eine Runde")
        #expect(TMDBKeyConfiguration.vendedKey(store: setup.store) == nil, "der abgelehnte Schlüssel kommt nicht zurück")
        #expect(
            VendedKeyState.load(from: setup.isolated.defaults, keys: .tmdb).fetchedAt == nil,
            "und gilt nicht als frisch geholt"
        )
        #expect(await setup.vendor.haltedReason == nil, "eine Pause, kein Halt")

        setup.clock.advance(by: MetadataKeyVendor.backoff[0] - 1)
        await setup.vendor.refreshIfNeeded()
        #expect(await setup.transport.challengeCalls == anfangs + 1, "eine Sekunde vor Ende der Pause: nichts")

        setup.clock.advance(by: 1)
        await setup.vendor.refreshIfNeeded()
        #expect(await setup.transport.challengeCalls == anfangs + 2, "danach die nächste Runde")
        #expect(TMDBKeyConfiguration.vendedKey(store: setup.store) == nil, "und wieder nicht abgelegt")
    }

    /// Eine Welle verspäteter 401 zum selben Schlüssel — wie sie auftritt, wenn mehrere Anfragen mit dem
    /// alten Schlüssel unterwegs waren — löst genau eine Runde aus und danach nichts mehr.
    @Test func manyLateRejectionsForTheSameKeyTriggerExactlyOneRound() async throws {
        let setup = try await makeSetup()
        defer { setup.isolated.defaults.removePersistentDomain(forName: setup.isolated.name) }
        let abgelehnt = fingerprint(of: Fixtures.firstKey)
        let anfangs = await setup.transport.challengeCalls

        let vendor = setup.vendor
        await withTaskGroup(of: Void.self) { group in
            for _ in 0..<20 { group.addTask { await vendor.discardAndRefresh(matching: abgelehnt) } }
        }
        for _ in 0..<20 { await vendor.discardAndRefresh(matching: abgelehnt) }

        #expect(await setup.transport.challengeCalls == anfangs + 1, "vierzig Meldungen, eine Runde")
    }

    /// Kennt der Dienst die Installation nicht mehr, weist er die Assertion ab, und der Vendor bescheinigt sich
    /// neu. Auch auf diesem Umweg legt er den abgelehnten Schlüssel nicht wieder ab.
    @Test func theSameKeyAfterTheAttestationFallbackIsNotStoredEither() async throws {
        let setup = try await makeSetup()
        defer { setup.isolated.defaults.removePersistentDomain(forName: setup.isolated.name) }
        let abgelehnt = fingerprint(of: Fixtures.firstKey)
        await setup.transport.rejectAssertions(with: .untrusted)
        let bescheinigungenVorher = await setup.transport.attestCalls

        await setup.vendor.discardAndRefresh(matching: abgelehnt)

        #expect(await setup.transport.attestCalls == bescheinigungenVorher + 1, "der Umweg über die Bescheinigung")
        #expect(TMDBKeyConfiguration.vendedKey(store: setup.store) == nil, "derselbe Schlüssel wird nicht abgelegt")
    }

    /// Bleibt der Dienst bei seinem Schlüssel, wächst die Pause wie bei jedem anderen Fehlschlag — bis der
    /// Betreiber das Secret tauscht und ein anderer Schlüssel ankommt.
    @Test func theVendorKeepsWaitingUntilTheServiceHasSomethingNew() async throws {
        let setup = try await makeSetup()
        defer { setup.isolated.defaults.removePersistentDomain(forName: setup.isolated.name) }
        let abgelehnt = fingerprint(of: Fixtures.firstKey)

        await setup.vendor.discardAndRefresh(matching: abgelehnt) // unverändert, Pause von 30 s
        setup.clock.advance(by: MetadataKeyVendor.backoff[0])
        await setup.vendor.refreshIfNeeded() // wieder unverändert, Pause von 120 s
        await setup.transport.rotate(to: Fixtures.secondKey)

        setup.clock.advance(by: MetadataKeyVendor.backoff[1] - 1)
        await setup.vendor.refreshIfNeeded()
        #expect(TMDBKeyConfiguration.vendedKey(store: setup.store) == nil, "die zweite Pause ist länger als die erste")

        setup.clock.advance(by: 1)
        await setup.vendor.refreshIfNeeded()
        #expect(TMDBKeyConfiguration.vendedKey(store: setup.store) == Fixtures.secondKey, "nach der Pause: erneuert")
    }

    // MARK: - Ein anderer Schlüssel löst die Sperre

    /// Mit dem neuen Schlüssel ist die Sperre erledigt: Der nächste reguläre Abruf ist ein ganz gewöhnlicher
    /// Erfolg, und eine spätere Ablehnung des neuen Schlüssels funktioniert wieder von vorn.
    @Test func aNewKeyResolvesTheRejectionAndTheNextRejectionWorksAgain() async throws {
        let setup = try await makeSetup()
        defer { setup.isolated.defaults.removePersistentDomain(forName: setup.isolated.name) }
        let erster = fingerprint(of: Fixtures.firstKey)
        let zweiter = fingerprint(of: Fixtures.secondKey)

        await setup.transport.rotate(to: Fixtures.secondKey)
        await setup.vendor.discardAndRefresh(matching: erster)
        #expect(TMDBKeyConfiguration.vendedKey(store: setup.store) == Fixtures.secondKey)
        await setup.transport.rotate(to: "tmdb-test-key-3")
        await setup.vendor.discardAndRefresh(matching: zweiter)
        #expect(TMDBKeyConfiguration.vendedKey(store: setup.store) == "tmdb-test-key-3")
        let aufrufe = await setup.transport.challengeCalls
        // Eine veraltete Ablehnung zum ersten Schlüssel tut nichts und wird nicht gemerkt.
        await setup.vendor.discardAndRefresh(matching: erster)
        #expect(await setup.transport.challengeCalls == aufrufe, "veraltet: kein Abruf")

        setup.clock.advance(by: Fixtures.freshness)
        await setup.vendor.refreshIfNeeded()

        #expect(await setup.transport.challengeCalls == aufrufe + 1, "der reguläre Abruf danach läuft")
        #expect(TMDBKeyConfiguration.vendedKey(store: setup.store) == "tmdb-test-key-3", "ein gewöhnlicher Erfolg")
    }

    /// Ohne Ablehnung ist ein unveränderter Schlüssel ein ganz gewöhnlicher Erfolg — die Sonderbehandlung
    /// gilt nur für einen Schlüssel, den der Anbieter selbst zurückwies.
    @Test func anUnchangedKeyOutsideOfARejectionIsAnOrdinarySuccess() async throws {
        let setup = try await makeSetup()
        defer { setup.isolated.defaults.removePersistentDomain(forName: setup.isolated.name) }

        setup.clock.advance(by: Fixtures.freshness)
        await setup.vendor.refreshIfNeeded()

        #expect(TMDBKeyConfiguration.vendedKey(store: setup.store) == Fixtures.firstKey)
        #expect(
            VendedKeyState.load(from: setup.isolated.defaults, keys: .tmdb).fetchedAt == setup.clock.value,
            "als frisch geholt verbucht"
        )
        let aufrufe = await setup.transport.challengeCalls
        setup.clock.advance(by: 1)
        await setup.vendor.refreshIfNeeded()
        #expect(await setup.transport.challengeCalls == aufrufe, "und keine Pause, kein neuer Abruf")
    }

    // MARK: - Was nicht an den Dienst geht, was nicht ins Protokoll gehört

    /// Der Abdruck des abgelehnten Schlüssels bleibt im Vendor: Der Transport bekommt nur Kennung, Challenge
    /// und Beleg — der Vertrag (`KeyVendorTransporting`) hat kein Feld dafür. Gegenprobe über alles, was
    /// ankam.
    @Test func theFingerprintNeverReachesTheTransport() async throws {
        let setup = try await makeSetup()
        defer { setup.isolated.defaults.removePersistentDomain(forName: setup.isolated.name) }
        let abgelehnt = fingerprint(of: Fixtures.firstKey)

        await setup.vendor.discardAndRefresh(matching: abgelehnt)
        setup.clock.advance(by: MetadataKeyVendor.backoff[0])
        await setup.vendor.refreshIfNeeded()

        let received = await setup.transport.receivedStrings
        #expect(!received.isEmpty, "es kam etwas an")
        for text in received {
            #expect(!text.contains(abgelehnt), "Abdruck beim Dienst: \(text)")
            #expect(!text.contains(Fixtures.firstKey))
        }
    }

    @Test func theUnchangedPathLogsOnlyFixedSentences() async throws {
        let recorder = Fixtures.LogRecorder()
        let setup = try await makeSetup(log: recorder.log)
        defer { setup.isolated.defaults.removePersistentDomain(forName: setup.isolated.name) }

        await setup.vendor.discardAndRefresh(matching: fingerprint(of: Fixtures.firstKey))

        let lines = recorder.lines
        #expect(lines.contains { $0.contains("lieferte das abgelehnte Geheimnis erneut") }, "der Fall wurde gesehen")
        let secrets = [
            Fixtures.firstKey, Fixtures.secondKey, fingerprint(of: Fixtures.firstKey),
            fingerprint(of: Fixtures.secondKey), "attest-key-1", "challenge-1",
        ]
        for line in lines {
            for secret in secrets { #expect(!line.contains(secret), "Geheimnis im Protokoll: \(line)") }
        }
    }
}
