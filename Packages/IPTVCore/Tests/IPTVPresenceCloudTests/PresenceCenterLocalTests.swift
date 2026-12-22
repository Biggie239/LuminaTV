import CryptoKit
import Foundation
import Synchronization
import Testing
import IPTVModels
import IPTVPresence
@testable import IPTVPresenceCloud

// Die Naht zum lokalen Netz (B-860 PR 3b, Entwurf Abschnitte 3 und 5).
//
// Namensliste (jede Zeile ein Test dieser Suite):
//   localPayloadsAdvanceTheSameRevisionClockAsCloudWrites
//   theVirtualClockWaitsForASleeperThatStartsLate
//   theVirtualClockStopsWhileAFetchHangs
//   ingestLocalUsesReceiptTimeAndPublishes
//   aProvisionalPlaybackReplacesTheKnownPeersStateAndHealsWithItsRealPresence
//   aLocalPayloadNeedsAReconciledKey
//   aKeyChangeFiresTheHookAndAnUnchangedKeyDoesNot
//   aLocalKeyMismatchRefetchesAtMostOncePerMinute
//   anUnavailableServerDuringALocalRefetchIsSkippedNotCompleted
//   theCenterKnowsOtherDevicesOnceAForeignRecordArrived
//   ownDownloadingFollowsTheOwnDownloadClaim
//   theLifecycleHandlerReportsKeyReadyOnceHaltedAndResumedWithoutANewKeyReady
@Suite(.serialized) struct PresenceCenterLocalTests {
    private let accountA = "acct-a"

    // MARK: Revisionszähler

    @Test func localPayloadsAdvanceTheSameRevisionClockAsCloudWrites() async throws {
        let fixture = await PresenceFixture.make(hasSingleConnection: true, localKey: 0x01, serverKey: 0x01)
        try await withFixtureGate(fixture) {
            await fixture.center.setOwnDownload(PresenceClaim(accounts: [accountA], startedAt: fixture.time.now))
            await fixture.center.start(accountID: accountA, deviceName: "iPhone")
            await eventually { await fixture.client.savedPresences.count == 1 }

            let first = try #require(await fixture.center.makeLocalPresencePayload())
            let second = try #require(await fixture.center.makeLocalPresencePayload())
            #expect(first.activity.download?.accounts == [accountA])
            #expect(first.deviceName == "iPhone")

            // Danach wieder eine Cloud-Schreibung: Sie muss über der letzten LAN-Revision liegen.
            await fixture.center.setOwnDownload(nil)
            await fixture.time.advance(by: 2)
            await eventually { await fixture.client.savedPresences.count == 2 }

            let cloud = try await fixture.writtenPayloads(key: 0x01)
            // Ohne diese Grenze reißt ein ausgebliebener Schreibvorgang den ganzen Testprozess mit (B-983).
            try #require(cloud.count == 2)
            let all = fixture.identity.revisionHistory
            #expect(all.count == 4)
            #expect(zip(all, all.dropFirst()).allSatisfy { $0 < $1 })
            #expect(cloud[0].revision < first.revision)
            #expect(first.revision < second.revision)
            #expect(second.revision < cloud[1].revision)
            // Jede LAN-Revision wurde vor der Weitergabe abgelegt.
            #expect(all.contains(first.revision) && all.contains(second.revision))
        }
    }

    /// Regression zu B-983: Startet der Zeit-Task der Koaleszenz spät, darf die virtuelle Uhr nicht an ihm
    /// vorbeilaufen. Vorher blieb die zweite Schreibung aus, und der Test oben stürzte beim Zugriff darauf ab.
    @Test func theVirtualClockWaitsForASleeperThatStartsLate() async throws {
        let fixture = await PresenceFixture.make(
            hasSingleConnection: true, localKey: 0x01, serverKey: 0x01, sleepStartDelay: .milliseconds(100)
        )
        await withFixtureGate(fixture) {
            await fixture.center.setOwnDownload(PresenceClaim(accounts: [accountA], startedAt: fixture.time.now))
            await fixture.center.start(accountID: accountA, deviceName: "iPhone")
            await eventually { await fixture.client.savedPresences.count == 1 }

            await fixture.center.setOwnDownload(nil)
            await fixture.time.advance(by: 1)
            #expect(await fixture.client.savedPresences.count == 2)
        }
    }

    /// Hängt ein Abruf, endet das Warten der Uhr an seiner Grenze mit einer Meldung, und die Zeit bleibt stehen.
    @Test func theVirtualClockStopsWhileAFetchHangs() async throws {
        let fixture = await PresenceFixture.make(
            localKey: 0x01, serverKey: 0x01, restTimeout: .milliseconds(50)
        )
        await withFixtureGate(fixture) {
            await fixture.client.holdNextFetch()
            await fixture.center.start(accountID: accountA, deviceName: "iPhone")
            await eventually { await fixture.client.isFetchHeld }
            let before = fixture.time.now

            // Wächter: Wartete die Uhr wieder auf den Abruf selbst, hinge der Test sonst für immer. Er gibt ihn frei,
            // und die Prüfung auf den noch gehaltenen Abruf schlägt fehl.
            let client = fixture.client
            let watchdog = Task {
                try await Task.sleep(for: .seconds(20))
                await client.releaseHeldFetch()
            }
            await withKnownIssue { await fixture.time.advance(by: 10) }
            watchdog.cancel()
            #expect(await fixture.client.isFetchHeld, "Die Uhr wartete auf den Abruf statt auf ihre Grenze.")
            #expect(fixture.time.now == before)

            await fixture.client.releaseHeldFetch()
            await fixture.center.settle()
        }
    }

    @Test func aLocalPayloadNeedsAReconciledKey() async throws {
        let fixture = await PresenceFixture.make(hasSingleConnection: true)
        await withFixtureGate(fixture) {
            // Keine Sitzung.
            #expect(await fixture.center.makeLocalPresencePayload() == nil)
            #expect(await fixture.center.currentKey() == nil)
        }
        #expect(fixture.identity.revisionHistory.isEmpty)
    }

    // MARK: Empfang

    @Test func ingestLocalUsesReceiptTimeAndPublishes() async throws {
        let fixture = await PresenceFixture.make(localKey: 0x01, serverKey: 0x01)
        let peerA = PresenceDeviceID()
        let peerB = PresenceDeviceID()
        try await withFixtureGate(fixture) {
            await fixture.center.start(accountID: accountA, deviceName: "iPhone")
            await eventually { await fixture.client.fetchSince.count == 1 }
            await fixture.center.settle()
            let before = try #require(await fixture.snapshots().last)

            // Die Startzeit im Absender-Inhalt zählt für den Verfall nicht, der Empfang schon.
            let startedAt = fixture.time.now
            let received = fixture.time.now.addingTimeInterval(-250)
            let payloadA = PresencePayload(
                deviceID: peerA, deviceName: "iPad", activity: .playing(accounts: [accountA], startedAt: startedAt),
                revision: 7
            )
            #expect(await fixture.center.ingestLocal(payloadA, receivedAt: received))
            let after = try #require(await fixture.snapshots().last)
            #expect(after.revision > before.revision)
            #expect(after.occupants.map(\.deviceID) == [peerA.description])
            #expect(after.occupants.first?.expiresAt == received.addingTimeInterval(300))

            // Dieselbe Meldung ein zweites Mal ändert nichts und veröffentlicht nichts.
            #expect(await fixture.center.ingestLocal(payloadA, receivedAt: received) == false)
            #expect(await fixture.snapshots().last?.revision == after.revision)

            // Vor 300 Sekunden empfangen: schon erloschen, kein Belegender.
            let stale = PresencePayload(
                deviceID: peerB, deviceName: "Apple TV", activity: .playing(accounts: [accountA], startedAt: startedAt),
                revision: 3
            )
            _ = await fixture.center.ingestLocal(stale, receivedAt: fixture.time.now.addingTimeInterval(-300))
            #expect(await fixture.snapshots().last?.occupants.map(\.deviceID) == [peerA.description])
        }
    }

    @Test func aProvisionalPlaybackReplacesTheKnownPeersStateAndHealsWithItsRealPresence() async throws {
        let fixture = await PresenceFixture.make(localKey: 0x01, serverKey: 0x01)
        let peer = PresenceDeviceID()
        try await withFixtureGate(fixture) {
            await fixture.center.start(accountID: accountA, deviceName: "iPhone")
            await eventually { await fixture.client.fetchSince.count == 1 }
            await fixture.center.settle()

            // Unbekanntes Gerät: kein erfundener Platzhalter.
            #expect(await fixture.center.ingestProvisionalPlayback(
                from: peer, account: accountA, receivedAt: fixture.time.now
            ) == false)

            let idle = PresencePayload(deviceID: peer, deviceName: "iPad", activity: .idle, revision: 10)
            _ = await fixture.center.ingestLocal(idle, receivedAt: fixture.time.now)
            #expect(await fixture.snapshots().last?.occupants.isEmpty == true)

            #expect(await fixture.center.ingestProvisionalPlayback(
                from: peer, account: accountA, receivedAt: fixture.time.now
            ))
            let occupant = try #require(await fixture.snapshots().last?.occupants.first)
            #expect(occupant.kind == .playback)
            #expect(occupant.deviceName == "iPad")
            #expect(occupant.account == accountA)
            #expect(occupant.expiresAt == fixture.time.now.addingTimeInterval(60))

            // Die echte Meldung (höhere Revision) ersetzt den Platzhalter.
            let real = PresencePayload(
                deviceID: peer, deviceName: "iPad",
                activity: .playing(accounts: [accountA], startedAt: fixture.time.now), revision: 11
            )
            _ = await fixture.center.ingestLocal(real, receivedAt: fixture.time.now.addingTimeInterval(3))
            let healed = try #require(await fixture.snapshots().last?.occupants.first)
            #expect(healed.expiresAt == fixture.time.now.addingTimeInterval(303))
        }
    }

    // MARK: Schlüssel

    @Test func aKeyChangeFiresTheHookAndAnUnchangedKeyDoesNot() async throws {
        let fixture = await PresenceFixture.make(localKey: 0x01, serverKey: 0x01)
        let fired = Flag(false)
        let count = CallCounter()
        await fixture.center.setKeyChangeHandler {
            fired.value = true
            count.increment()
        }
        try await withFixtureGate(fixture) {
            await fixture.center.start(accountID: accountA, deviceName: "iPhone")
            await eventually { await fixture.client.fetchSince.count == 1 }
            await fixture.center.settle()
            // Der Schlüssel stimmte schon: keine Meldung.
            #expect(!fired.value)
            #expect(await fixture.center.currentKey() != nil)

            // Ein anderes Gerät hat den Schlüssel gewechselt; das nächste Nachholen übernimmt ihn.
            await fixture.client.setServerKey(TestKeys.record(0x02))
            #expect(await fixture.center.refetchKeyAfterLocalMismatch() == .completed)
            #expect(fired.value)
            #expect(count.value == 1)
        }
        #expect(fixture.identity.key == Data(repeating: 0x02, count: 32))
    }

    @Test func aLocalKeyMismatchRefetchesAtMostOncePerMinute() async throws {
        let fixture = await PresenceFixture.make(localKey: 0x01, serverKey: 0x01)
        try await withFixtureGate(fixture) {
            // Ohne Sitzung wird nichts geholt.
            #expect(await fixture.center.refetchKeyAfterLocalMismatch() == .skipped)
            await fixture.center.start(accountID: accountA, deviceName: "iPhone")
            await eventually { await fixture.client.fetchSince.count == 1 }
            await fixture.center.settle()
            let baseline = await fixture.client.fetchKeyCalls

            #expect(await fixture.center.refetchKeyAfterLocalMismatch() == .completed)
            #expect(await fixture.client.fetchKeyCalls == baseline + 1)
            // Innerhalb der Minute: keine zweite Anfrage an CloudKit, so oft das Netz auch anklopft.
            for _ in 0..<5 {
                #expect(await fixture.center.refetchKeyAfterLocalMismatch() == .skipped)
            }
            await fixture.time.advance(by: 59)
            #expect(await fixture.center.refetchKeyAfterLocalMismatch() == .skipped)
            #expect(await fixture.client.fetchKeyCalls == baseline + 1)
            await fixture.time.advance(by: 1)
            #expect(await fixture.center.refetchKeyAfterLocalMismatch() == .completed)
            #expect(await fixture.client.fetchKeyCalls == baseline + 2)
        }
    }

    @Test func anUnavailableServerDuringALocalRefetchIsSkippedNotCompleted() async throws {
        let fixture = await PresenceFixture.make(localKey: 0x01, serverKey: 0x01)
        try await withFixtureGate(fixture) {
            await fixture.center.start(accountID: accountA, deviceName: "iPhone")
            await eventually { await fixture.client.fetchSince.count == 1 }
            await fixture.center.settle()
            // Der Server ist nicht erreichbar: Daraus darf der Link nicht schließen, das Gegenüber bleibe fremd.
            await fixture.client.setFetchKeyError(.transient(retryAfter: nil))
            #expect(await fixture.center.refetchKeyAfterLocalMismatch() == .skipped)
            await fixture.client.setFetchKeyError(nil)
            await fixture.time.advance(by: 60)
            #expect(await fixture.center.refetchKeyAfterLocalMismatch() == .completed)
        }
    }

    @Test func theCenterKnowsOtherDevicesOnceAForeignRecordArrived() async throws {
        let fixture = await PresenceFixture.make(localKey: 0x01, serverKey: 0x01)
        try await withFixtureGate(fixture) {
            #expect(await fixture.center.knowsOtherDevices() == false)
            await fixture.center.start(accountID: accountA, deviceName: "iPhone")
            await eventually { await fixture.client.fetchSince.count == 1 }
            await fixture.center.settle()
            // Nur das eigene Gerät in der Zone: kein zweites.
            #expect(await fixture.center.knowsOtherDevices() == false)

            // Ein fremdes Gerät, dessen Meldung schon erloschen ist, zählt trotzdem als „bekannt“.
            let old = try fixture.foreignRecord(
                activity: .idle, key: 0x01, modifiedAgo: 4_000
            )
            await fixture.client.queueBatch([old])
            _ = await fixture.center.fetchNow(reason: .manual)
            #expect(await fixture.center.knowsOtherDevices())
        }
    }

    @Test func ownDownloadingFollowsTheOwnDownloadClaim() async throws {
        let fixture = await PresenceFixture.make(localKey: 0x01, serverKey: 0x01)
        await fixture.center.setOwnDownload(PresenceClaim(accounts: [accountA], startedAt: fixture.time.now))
        #expect(await fixture.center.isOwnDownloading(account: accountA))
        #expect(await fixture.center.isOwnDownloading(account: "andere") == false)
        await fixture.center.setOwnDownload(nil)
        #expect(await fixture.center.isOwnDownloading(account: accountA) == false)
    }

    @Test func theLifecycleHandlerReportsKeyReadyOnceHaltedAndResumedWithoutANewKeyReady() async throws {
        let fixture = await PresenceFixture.make(localKey: 0x01, serverKey: 0x01)
        let events = EventLog()
        await fixture.center.setLifecycleHandler { events.append($0) }
        await withFixtureGate(fixture) {
            await fixture.center.start(accountID: accountA, deviceName: "iPhone")
            await eventually { await fixture.client.fetchSince.count == 1 }
            await fixture.center.settle()
            #expect(events.value == [.keyReady])

            // Der iCloud-Abgleich wird ausgeschaltet: der nächste Anlass hält den Dienst an.
            fixture.syncEnabled.value = false
            _ = await fixture.center.fetchNow(reason: .manual)
            #expect(events.value == [.keyReady, .halted])
            #expect(await fixture.center.currentKey() == nil)

            // Der Abgleich ist wieder an: Der nächste Anlass hebt den Halt auf. Der Schlüssel bleibt — es gibt
            // `resumed`, aber kein zweites `keyReady`.
            fixture.syncEnabled.value = true
            _ = await fixture.center.fetchNow(reason: .manual)
            #expect(events.value == [.keyReady, .halted, .resumed])
            #expect(await fixture.center.currentKey() != nil)
        }
    }
}

private final class EventLog: Sendable {
    private let items = Mutex<[PresenceLifecycleEvent]>([])
    func append(_ event: PresenceLifecycleEvent) { items.withLock { $0.append(event) } }
    var value: [PresenceLifecycleEvent] { items.withLock { $0 } }
}

/// Zählt Aufrufe aus nicht-isolierten Handlern.
private final class CallCounter: Sendable {
    private let count = Mutex(0)
    func increment() { count.withLock { $0 += 1 } }
    var value: Int { count.withLock { $0 } }
}
