import Foundation
import IPTVModels
import IPTVSync
import Testing
@testable import IPTVMetadata

/// Verbindungsverwaltung unter Überschneidung — Verbinden als Vorgang, Abgleich
/// gegen Verbinden, überholte Proben, Reset-Sperre und ausstehendes Aufräumen.
/// Alle Überschneidungen laufen über Übergabepunkte (Latches) — keine echte Wartezeit.
@Suite struct MDBListServiceConnectionOverlapTests {
    private func fingerprint(_ key: String) -> String { MDBListKeyConfiguration.fingerprint(of: key) }

    // MARK: - Verbinden ist ein Vorgang

    @Test func disconnectingWhileTheKeyCheckRunsSupersedesTheConnect() async throws {
        let bed = try MDBListServiceBed()
        let latch = MDBListTestLatch()
        bed.transport.setLatch(latch)

        let task = Task { await bed.service.connect(mdblistTestKey) }
        await latch.waitForArrivals(1)
        #expect(await bed.service.disconnect() == .disconnected)
        await latch.open()

        #expect(await task.value == .superseded)
        #expect(bed.keychain.isEmpty)
        #expect(bed.state == nil)
        #expect(bed.lastSeen == nil)
        #expect(await bed.service.status() == .notConnected)
    }

    @Test func aNewerConnectWithAnotherKeyWinsOverTheOldAnswer() async throws {
        let bed = try MDBListServiceBed()
        let latch = MDBListTestLatch()
        bed.transport.setLatch(latch)

        let first = Task { await bed.service.connect(mdblistTestKey) }
        await latch.waitForArrivals(1)
        let second = Task { await bed.service.connect(mdblistOtherTestKey) }
        await latch.waitForArrivals(2)
        await latch.open()

        #expect(await first.value == .superseded)
        #expect(await second.value == .connected(username: "erfundener_nutzer"))
        #expect(bed.keychain.text == mdblistOtherTestKey)
        #expect(bed.state?.fingerprint == fingerprint(mdblistOtherTestKey))
        #expect(bed.lastSeen == fingerprint(mdblistOtherTestKey))
    }

    @Test func cancellingTheConnectLeavesNothingBehind() async throws {
        let bed = try MDBListServiceBed()
        let latch = MDBListTestLatch()
        bed.transport.setLatch(latch)

        let task = Task { await bed.service.connect(mdblistTestKey) }
        await latch.waitForArrivals(1)
        task.cancel()
        await latch.open()

        #expect(await task.value == .superseded)
        #expect(bed.keychain.isEmpty)
        #expect(bed.state == nil)
        #expect(bed.generation == 0)
    }

    @Test func aResetDuringTheKeyCheckSupersedesTheConnect() async throws {
        let bed = try MDBListServiceBed()
        let quiesce = ActivityQuiesce()

        await ActivityQuiesce.$current.withValue(quiesce) {
            let latch = MDBListTestLatch()
            bed.transport.setLatch(latch)
            let task = Task { await bed.service.connect(mdblistTestKey) }
            await latch.waitForArrivals(1)
            quiesce.engage()
            quiesce.release()
            await latch.open()

            #expect(await task.value == .superseded)
        }
        #expect(bed.keychain.isEmpty)
        #expect(bed.state == nil)
    }

    // MARK: - Reset-Sperre: Verbinden und Trennen ändern nichts halb

    @Test func connectingDuringAResetReportsResetInProgressAndStoresNothing() async throws {
        let bed = try MDBListServiceBed()
        let quiesce = ActivityQuiesce()
        quiesce.engage()

        let outcome = await ActivityQuiesce.$current.withValue(quiesce) { await bed.service.connect(mdblistTestKey) }
        #expect(outcome == .resetInProgress)
        #expect(bed.keychain.isEmpty)
        #expect(bed.generation == 0)
        #expect(bed.transport.urls.isEmpty)
    }

    @Test func aResetStartingAfterTheKeyCheckReportsResetInProgressAndStoresNothing() async throws {
        let bed = try MDBListServiceBed()
        let quiesce = ActivityQuiesce()

        await ActivityQuiesce.$current.withValue(quiesce) {
            let latch = MDBListTestLatch()
            bed.transport.setLatch(latch)
            let task = Task { await bed.service.connect(mdblistTestKey) }
            await latch.waitForArrivals(1)
            quiesce.engage()
            await latch.open()

            #expect(await task.value == .resetInProgress)
        }
        #expect(bed.keychain.isEmpty)
        #expect(bed.state == nil)
        #expect(bed.lastSeen == nil)
    }

    @Test func disconnectingDuringAResetReportsResetInProgressAndChangesNothing() async throws {
        let bed = try MDBListServiceBed()
        _ = await bed.service.connect(mdblistTestKey)
        try bed.seed()
        let epoch = await bed.service.connectionEpoch
        let quiesce = ActivityQuiesce()
        quiesce.engage()

        let outcome = await ActivityQuiesce.$current.withValue(quiesce) { await bed.service.disconnect() }
        #expect(outcome == .resetInProgress)
        // Nichts halb: Schlüssel, Zustand, Abdruck, Zeilen und Zähler bleiben, kein Merker.
        #expect(bed.keychain.text == mdblistTestKey)
        #expect(bed.state?.username == "erfundener_nutzer")
        #expect(bed.lastSeen == fingerprint(mdblistTestKey))
        #expect(try bed.hasRatings)
        #expect(!bed.isCleanupPending)
        #expect(bed.generation == 1)
        #expect(await bed.service.connectionEpoch == epoch)
        #expect(await bed.service.status() != .notConnected)
    }

    // MARK: - Abgleich gegen Verbinden

    @Test func aReconcileObservedWhileConnectingSupersedesTheConnect() async throws {
        let bed = try MDBListServiceBed()
        _ = await bed.service.connect(mdblistTestKey)
        let latch = MDBListTestLatch()
        bed.transport.setLatch(latch)

        let task = Task { await bed.service.connect(mdblistOtherTestKey) }
        await latch.waitForArrivals(1)
        // Ein dritter Schlüssel B trifft über iCloud ein und wird beobachtet.
        let third = "yykey3thirdkey2only1fake0"
        bed.keychain.put(third)
        await bed.service.reconcile()
        await latch.open()

        #expect(await task.value == .superseded)
        #expect(bed.keychain.text == third)
        #expect(bed.lastSeen == fingerprint(third))
        #expect(bed.generation == 2)
        #expect(bed.state == nil)
    }

    @Test func aReconcileAfterTheConnectSeesNoChange() async throws {
        let bed = try MDBListServiceBed()
        _ = await bed.service.connect(mdblistTestKey)
        #expect(await bed.service.connect(mdblistOtherTestKey) == .connected(username: "erfundener_nutzer"))
        let generation = bed.generation

        await bed.service.reconcile()
        #expect(bed.generation == generation)
        #expect(bed.lastSeen == fingerprint(mdblistOtherTestKey))
        #expect(bed.state?.fingerprint == fingerprint(mdblistOtherTestKey))
    }

    @Test func aReconcileSeeingTheKeyVanishCleansUpAndSupersedesTheConnect() async throws {
        let bed = try MDBListServiceBed()
        _ = await bed.service.connect(mdblistTestKey)
        try bed.seed()
        let latch = MDBListTestLatch()
        bed.transport.setLatch(latch)

        let task = Task { await bed.service.connect(mdblistOtherTestKey) }
        await latch.waitForArrivals(1)
        bed.keychain.put(nil)
        await bed.service.reconcile()
        await latch.open()

        #expect(await task.value == .superseded)
        #expect(bed.keychain.isEmpty)
        #expect(bed.lastSeen == nil)
        #expect(bed.state == nil)
        #expect(try !bed.hasRatings)
        #expect(!bed.isCleanupPending)
    }

    // MARK: - Überholte Probe mit demselben Schlüssel

    @Test func aSupersededProbeWithTheStoredKeySetsNoRejection() async throws {
        let calls = MDBListCallCounter()
        let bed = try MDBListServiceBed(reply: { url in
            guard url.absoluteString.contains(mdblistTestKey) else {
                return MDBListScriptedTransport.account(username: "zweiter_nutzer")
            }
            // Der erste Abruf mit dem Schlüssel gelingt, jeder spätere liefert 401.
            return calls.next() == 1 ? MDBListScriptedTransport.account() : MDBListScriptedTransport.status(401)
        })
        #expect(await bed.service.connect(mdblistTestKey) == .connected(username: "erfundener_nutzer"))
        let first = MDBListTestLatch()
        let second = MDBListTestLatch()

        bed.transport.setLatch(first)
        let sameKey = Task { await bed.service.connect(mdblistTestKey) }
        await first.waitForArrivals(1)
        bed.transport.setLatch(second)
        let newer = Task { await bed.service.connect(mdblistOtherTestKey) }
        await second.waitForArrivals(1)

        // Die ältere Probe (derselbe, schon gespeicherte Schlüssel) kommt mit 401 zurück, während die neuere noch wartet.
        await first.open()
        #expect(await sameKey.value == .superseded)
        #expect(bed.state?.isRejected != true)
        #expect(bed.state?.username == "erfundener_nutzer")
        #expect(await bed.service.status() != .rejected)

        await second.open()
        #expect(await newer.value == .connected(username: "zweiter_nutzer"))
        #expect(bed.state?.fingerprint == fingerprint(mdblistOtherTestKey))
        #expect(bed.state?.isRejected == false)
    }

    @Test func aProbeNeverWritesPersistentStateNotEvenOnA401() async throws {
        let bed = try MDBListServiceBed(key: mdblistTestKey, reply: { _ in MDBListScriptedTransport.status(401) })
        bed.seedState { $0.username = "alt" }

        #expect(await bed.service.connect(mdblistTestKey) == .invalidKey)
        #expect(bed.state?.username == "alt")
        #expect(bed.state?.isRejected == false)
    }
}
