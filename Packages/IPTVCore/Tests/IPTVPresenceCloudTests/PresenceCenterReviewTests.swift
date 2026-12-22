// Regressionen zu den drei Befunden an PR #629 (B-860 PR 2b).
//
// Namensliste (jede Zeile ein Test dieser Suite):
//   Befund 1  aKeyFetchReleasedWithAMissingZoneAfterStopCreatesNoZone
//             aLateNotAuthenticatedFromAnEndedSessionDoesNotEndTheNextSession
//   Befund 2  aDeltaWithANewKeyIsReadAgainAfterATransientKeyFetchFailure
//             aDeltaWithANewKeyIsReadAgainAfterATransientKeySaveFailure
//             aDeferredBatchKeepsThePollingAliveForAnIdleDevice
//   Takt begrenzen
//             aDeferredBatchWithoutAConsumerCausesNoExtraFetches
//             persistentFetchFailuresBackOffUpToFiveMinutesAndASuccessResetsTo30Seconds
//             theExtraRetryClockEndsWhenTheLastConsumerLeaves
//   Nachtrag  anExternalSuccessShortensARunningBackoffSleepTo30Seconds
//   Befund 3  anExistingDownloadIsPublishedRightAfterTheFirstKeySyncWithoutATimeJump
import Foundation
import Testing
import IPTVModels
import IPTVPresence
@testable import IPTVPresenceCloud

@Suite(.serialized) struct PresenceCenterReviewTests {
    private let accountA = "acct-a"

    // MARK: Befund 1

    @Test func aKeyFetchReleasedWithAMissingZoneAfterStopCreatesNoZone() async {
        let fixture = await PresenceFixture.make()
        await fixture.client.holdNextKeyFetch(releasingWith: .zoneNotFound)
        await withFixtureGate(fixture) {
            await fixture.center.start(accountID: accountA, deviceName: "iPhone")
            await eventually { await fixture.client.isKeyFetchHeld }
            await fixture.center.stop()
            let zonesBefore = await fixture.client.ensureZoneCalls
            let callsBefore = await fixture.client.totalCalls

            await fixture.client.releaseHeldKeyFetch()
            await fixture.time.advance(by: 5)

            // Der verspätete Fehler der beendeten Sitzung löst keine Cloud-Mutation mehr aus.
            #expect(await fixture.client.ensureZoneCalls == zonesBefore)
            #expect(await fixture.client.totalCalls == callsBefore)
        }
    }

    @Test func aLateNotAuthenticatedFromAnEndedSessionDoesNotEndTheNextSession() async {
        let fixture = await PresenceFixture.make(randomKeys: [0xA1, 0xA2])
        await fixture.client.holdNextKeySave(releasingWith: .notAuthenticated)
        await withFixtureGate(fixture) {
            await fixture.center.start(accountID: "acct-a", deviceName: "iPhone")
            await eventually { await fixture.client.isKeySaveHeld }
            await fixture.center.stop()

            // Sitzung B läuft sauber durch (ihr Speichern ist nicht angehalten).
            await fixture.center.start(accountID: "acct-b", deviceName: "iPhone")
            await eventually { await fixture.client.fetchSince.count == 1 }
            await fixture.center.settle()
            let published = await fixture.snapshots().count

            await fixture.client.releaseHeldKeySave()
            await fixture.time.advance(by: 5)

            // B bleibt aktiv und veröffentlicht keine zusätzliche leere Aufnahme.
            #expect(await fixture.snapshots().count == published)
            #expect(await fixture.center.fetchNow(reason: .manual) == .completed)
        }
    }

    // MARK: Befund 2

    /// Ein Delta bringt einen neuen Schlüssel; der erste Schlüsselabruf scheitert vorübergehend. Der Token
    /// bleibt stehen, der nächste Anlass liest dieselbe Charge erneut — der Server-Record ist unverändert,
    /// das fremde Gerät muss nicht noch einmal schreiben.
    @Test func aDeltaWithANewKeyIsReadAgainAfterATransientKeyFetchFailure() async throws {
        let fixture = await PresenceFixture.make(localKey: 0x01, serverKey: 0x01)
        let peer = PresenceDeviceID()
        try await withFixtureGate(fixture) {
            await fixture.center.start(accountID: accountA, deviceName: "iPhone")
            await eventually { await fixture.client.fetchSince.count == 1 }
            await fixture.center.settle()

            await fixture.client.setServerKey(TestKeys.record(0x02))
            let record = try fixture.foreignRecord(
                device: peer, activity: .downloading(accounts: ["acct-x"], startedAt: fixture.time.now), key: 0x02
            )
            await fixture.client.queueBatch([record], token: Data("t1".utf8))
            await fixture.client.setFetchKeyError(.transient(retryAfter: nil))
            #expect(await fixture.center.fetchNow(reason: .manual) == .failed)
            #expect(await fixture.snapshots().last?.occupants.isEmpty == true)

            // Der Server liefert dieselbe Charge erneut, weil der Token nicht weitergerückt ist.
            await fixture.client.setFetchKeyError(nil)
            await fixture.client.queueBatch([record], token: Data("t1".utf8))
            #expect(await fixture.center.fetchNow(reason: .manual) == .completed)
        }
        let since = await fixture.client.fetchSince
        #expect(since[since.count - 1] == since[since.count - 2])
        #expect(await fixture.snapshots().last?.occupants.map(\.deviceID) == [peer.description])
        #expect(fixture.identity.key == Data(repeating: 0x02, count: 32))
    }

    @Test func aDeltaWithANewKeyIsReadAgainAfterATransientKeySaveFailure() async throws {
        let fixture = await PresenceFixture.make(localKey: 0x01, serverKey: 0x01)
        let peer = PresenceDeviceID()
        try await withFixtureGate(fixture) {
            await fixture.center.start(accountID: accountA, deviceName: "iPhone")
            await eventually { await fixture.client.fetchSince.count == 1 }
            await fixture.center.settle()

            await fixture.client.setServerKey(TestKeys.record(0x02))
            let record = try fixture.foreignRecord(
                device: peer, activity: .downloading(accounts: ["acct-x"], startedAt: fixture.time.now), key: 0x02
            )
            await fixture.client.queueBatch([record], token: Data("t1".utf8))
            fixture.identity.failNextKeySave()
            #expect(await fixture.center.fetchNow(reason: .manual) == .failed)
            #expect(await fixture.snapshots().last?.occupants.isEmpty == true)
            // Der Schlüssel liegt weiter unverändert lokal; nichts wurde halb übernommen.
            #expect(fixture.identity.key == Data(repeating: 0x01, count: 32))

            await fixture.client.queueBatch([record], token: Data("t1".utf8))
            #expect(await fixture.center.fetchNow(reason: .manual) == .completed)
        }
        let since = await fixture.client.fetchSince
        #expect(since[since.count - 1] == since[since.count - 2])
        #expect(await fixture.snapshots().last?.occupants.map(\.deviceID) == [peer.description])
    }

    /// Ein wartendes (idle) Gerät ohne aktiven Peer pollt sonst nie: Eine zurückgestellte Charge hält den
    /// Takt am Laufen, bis ein Zyklus sauber durchgeht.
    @Test func aDeferredBatchKeepsThePollingAliveForAnIdleDevice() async throws {
        let fixture = await PresenceFixture.make(localKey: 0x01, serverKey: 0x01)
        let peer = PresenceDeviceID()
        let consumer = await subscribe(fixture)
        defer { consumer.cancel() }
        try await withFixtureGate(fixture) {
            await fixture.center.start(accountID: accountA, deviceName: "iPhone")
            await fixture.center.appBecameActive()
            await fixture.client.setServerKey(TestKeys.record(0x02))
            let record = try fixture.foreignRecord(
                device: peer, activity: .downloading(accounts: ["acct-x"], startedAt: fixture.time.now), key: 0x02
            )
            await fixture.client.queueBatch([record], token: Data("t1".utf8))
            await fixture.client.setFetchKeyError(.transient(retryAfter: nil))
            #expect(await fixture.center.fetchNow(reason: .manual) == .failed)

            await fixture.client.setFetchKeyError(nil)
            await fixture.client.queueBatch([record], token: Data("t1".utf8))
            await fixture.time.advance(by: 30)
        }
        #expect(await fixture.snapshots().last?.occupants.map(\.deviceID) == [peer.description])
    }

    // MARK: Takt begrenzen

    private func subscribe(_ fixture: PresenceFixture) async -> Task<Void, Never> {
        let stream = await fixture.center.occupancyUpdates()
        return Task { for await _ in stream {} }
    }

    @discardableResult
    private func deferredBatch(_ fixture: PresenceFixture) async throws -> PresenceCloudRecord {
        await fixture.client.setServerKey(TestKeys.record(0x02))
        let record = try fixture.foreignRecord(
            activity: .downloading(accounts: ["acct-x"], startedAt: fixture.time.now), key: 0x02
        )
        await fixture.client.queueBatch([record], token: Data("t1".utf8))
        await fixture.client.setFetchKeyError(.transient(retryAfter: nil))
        #expect(await fixture.center.fetchNow(reason: .manual) == .failed)
        return record
    }

    /// Ohne Konsument (so ruht auch das Apple TV) gibt es nach einer zurückgestellten Charge keine
    /// zusätzlichen Abrufe; die externen Anlässe übernehmen.
    @Test func aDeferredBatchWithoutAConsumerCausesNoExtraFetches() async throws {
        let fixture = await PresenceFixture.make(localKey: 0x01, serverKey: 0x01)
        try await withFixtureGate(fixture) {
            await fixture.center.start(accountID: accountA, deviceName: "Apple TV")
            await fixture.center.appBecameActive()
            try await deferredBatch(fixture)
            let fetches = await fixture.client.fetchSince.count
            await fixture.time.advance(by: 900)
            #expect(await fixture.client.fetchSince.count == fetches)
            #expect(fixture.time.pendingSleepers == 0)
        }
    }

    /// Dauerhaft scheiternder Abruf: Abstände 30, 60, 120, 240, dann höchstens 300 s; ein Erfolg setzt auf
    /// 30 s zurück. Der normale Takt (hier: eigener Download) folgt demselben Backoff.
    @Test func persistentFetchFailuresBackOffUpToFiveMinutesAndASuccessResetsTo30Seconds() async {
        let fixture = await PresenceFixture.make(localKey: 0x01, serverKey: 0x01)
        await withFixtureGate(fixture) {
            await fixture.center.start(accountID: accountA, deviceName: "iPhone")
            await fixture.center.appBecameActive()
            await fixture.center.setOwnDownload(PresenceClaim(accounts: ["acct-a"], startedAt: fixture.time.now))
            await fixture.time.advance(by: 0)
            await fixture.client.setFetchChangesError(.transient(retryAfter: nil))

            // Erster Tick nach 30 s (scheitert), dann Abstände 30, 60, 120, 240, 300, 300.
            var expected = await fixture.client.fetchSince.count
            let gaps: [(Double, String)] = [
                (30, "erster Tick"), (30, "30"), (60, "60"), (120, "120"), (240, "240"), (300, "300"),
                (300, "300 (Deckel)")
            ]
            for (gap, label) in gaps {
                await fixture.time.advance(by: gap - 1)
                #expect(await fixture.client.fetchSince.count == expected, "zu früh vor \(label)")
                await fixture.time.advance(by: 1)
                expected += 1
                #expect(await fixture.client.fetchSince.count == expected, "kein Abruf bei \(label)")
            }

            // Erfolg beim nächsten Tick, danach wieder 30 s.
            await fixture.client.setFetchChangesError(nil)
            await fixture.time.advance(by: 299)
            let before = await fixture.client.fetchSince.count
            await fixture.time.advance(by: 1)
            #expect(await fixture.client.fetchSince.count == before + 1)
            await fixture.time.advance(by: 30)
            #expect(await fixture.client.fetchSince.count == before + 2)
        }
    }

    @Test func theExtraRetryClockEndsWhenTheLastConsumerLeaves() async throws {
        let fixture = await PresenceFixture.make(localKey: 0x01, serverKey: 0x01)
        let consumer = await subscribe(fixture)
        try await withFixtureGate(fixture) {
            await fixture.center.start(accountID: accountA, deviceName: "iPhone")
            await fixture.center.appBecameActive()
            let record = try await deferredBatch(fixture)
            // Mit Konsument tickt der Zusatz-Takt (der Server liefert die Charge erneut, der Schlüssel
            // bleibt unerreichbar, also bleibt sie zurückgestellt).
            await fixture.client.queueBatch([record], token: Data("t1".utf8))
            await fixture.time.advance(by: 30)
            let fetches = await fixture.client.fetchSince.count
            #expect(fetches >= 3)

            consumer.cancel()
            await eventually { fixture.time.pendingSleepers == 0 }
            await fixture.time.advance(by: 900)
            #expect(await fixture.client.fetchSince.count == fetches)
        }
    }

    /// Der Backoff steht bei 300 s; ein erfolgreicher externer Abruf (Push, `fetchNow`) holt den Takt auf
    /// 30 s ab jetzt zurück — vorher darf kein regulärer Abruf kommen, bei 30 s genau einer.
    @Test(arguments: [PresenceFetchReason.push, .manual])
    func anExternalSuccessShortensARunningBackoffSleepTo30Seconds(reason: PresenceFetchReason) async {
        let fixture = await PresenceFixture.make(localKey: 0x01, serverKey: 0x01)
        await withFixtureGate(fixture) {
            await fixture.center.start(accountID: accountA, deviceName: "iPhone")
            await fixture.center.appBecameActive()
            await fixture.center.setOwnDownload(PresenceClaim(accounts: ["acct-a"], startedAt: fixture.time.now))
            await fixture.time.advance(by: 0)
            await fixture.client.setFetchChangesError(.transient(retryAfter: nil))
            // Ticks bei 30, 60, 120, 240, 480, 780; danach schläft der Poll 300 s (bis 1080).
            for gap in [30.0, 30, 60, 120, 240, 300] { await fixture.time.advance(by: gap) }

            await fixture.time.advance(by: 1)
            await fixture.client.setFetchChangesError(nil)
            #expect(await fixture.center.fetchNow(reason: reason) == .completed)
            let fetches = await fixture.client.fetchSince.count

            await fixture.time.advance(by: 29)
            #expect(await fixture.client.fetchSince.count == fetches)
            await fixture.time.advance(by: 1)
            #expect(await fixture.client.fetchSince.count == fetches + 1)
        }
    }

    // MARK: Befund 3

    @Test func anExistingDownloadIsPublishedRightAfterTheFirstKeySyncWithoutATimeJump() async throws {
        let fixture = await PresenceFixture.make(localKey: 0x01, serverKey: 0x01)
        let claim = PresenceClaim(accounts: ["acct-a"], startedAt: fixture.time.now)
        try await withFixtureGate(fixture) {
            // Der Claim steht schon vor der Sitzung (wiederhergestellter Download, Bootstrap kommt später).
            await fixture.center.setOwnDownload(claim)
            await fixture.center.start(accountID: accountA, deviceName: "iPhone")
            await eventually { await fixture.client.savedPresences.count == 1 }
            await fixture.center.settle()
            #expect(await fixture.client.savedPresences.count == 1)

            // Dasselbe nach Stop und Start mit unverändertem Claim.
            await fixture.center.stop()
            await fixture.center.start(accountID: accountA, deviceName: "iPhone")
            await eventually { await fixture.client.savedPresences.count == 2 }
            await fixture.center.settle()
            #expect(await fixture.client.savedPresences.count == 2)
        }
        let payloads = try await fixture.writtenPayloads(key: 0x01)
        #expect(payloads.allSatisfy { $0.activity.download == claim })
        // Keine Zeit ist vergangen: Es war kein Erneuerungstick.
        #expect(fixture.time.now == fixture.time.start)
    }
}
