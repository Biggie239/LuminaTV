import CryptoKit
import Foundation
import Testing
import IPTVModels
import IPTVPresence
@testable import IPTVPresenceCloud

// Rennen und Verschränkungen des Präsenzdienstes (B-860 PR 2b, Entwurf Abschnitt 7).
//
// Namensliste (jede Zeile ein Test dieser Suite; die Reihenfolge folgt dem Entwurf — C9 bis C15 stehen in
// `PresenceCenterSessionTests.swift`):
//   C1  aLosingKeyCreationAdoptsTheServerKeyAndRewritesItsOwnPresence
//   C2  aForeignRecordWithANewerKeyIDTriggersExactlyOneKeyRefetch
//   C3  aStaleKeyIDRecordIsDroppedAfterASingleRefetch
//   C4  aMissingZoneRebuildsZoneKeyAndTokenAndPublishesAnEmptySnapshot
//   C5  anExpiredTokenRestartsFromScratchWithoutDuplicatingPeers
//   C6  overlappingTriggersRunOneFetchAndOneFollowUpWithIncreasingRevisions
//   C7  rapidClaimChangesCoalesceIntoASingleWriteWithTheFinalState
//   C8  aNonIdleActivityRenewsEveryTwoMinutesAndWritesIdleExactlyOnce
//
// Alle Tests laufen mit eigener Reset-Sperre, virtueller Zeit und einem Fake-Client; kein Test
// wartet auf echte Zeit außer kurzen Abfragen auf Tasks des Dienstes (`eventually`).
@Suite(.serialized) struct PresenceCenterTests {
    private let accountA = "acct-a"

    private func claim(_ fixture: PresenceFixture, account: String = "acct-a") -> PresenceClaim {
        PresenceClaim(accounts: [account], startedAt: fixture.time.now)
    }

    // MARK: C1

    @Test func aLosingKeyCreationAdoptsTheServerKeyAndRewritesItsOwnPresence() async throws {
        let fixture = await PresenceFixture.make(hasSingleConnection: true, randomKeys: [0x01])
        // Der Server hat im selben Augenblick den Schlüssel eines anderen Geräts bekommen.
        await fixture.client.setRacingKey(TestKeys.record(0x02))
        await withFixtureGate(fixture) {
            await fixture.center.setOwnDownload(claim(fixture))
            await fixture.center.start(accountID: accountA, deviceName: "iPhone")
            await eventually { await fixture.client.savedPresences.count >= 1 }
        }

        #expect(await fixture.client.saveKeyCalls == 1)
        #expect(fixture.identity.key == Data(repeating: 0x02, count: 32))
        // Jede geschriebene Präsenz ist mit dem Serverschlüssel versiegelt, keine mit dem eigenen.
        let payloads = try await fixture.writtenPayloads(key: 0x02)
        #expect(payloads.count == 1)
        #expect(payloads.first?.activity.download?.accounts == [accountA])
        for saved in await fixture.client.savedPresences {
            #expect(saved.sealed.keyID == PresenceKeyID.make(for: TestKeys.key(0x02)))
            #expect(saved.sealed.keyID != PresenceKeyID.make(for: TestKeys.key(0x01)))
        }
    }

    // MARK: C2

    @Test func aForeignRecordWithANewerKeyIDTriggersExactlyOneKeyRefetch() async throws {
        let fixture = await PresenceFixture.make(localKey: 0x01, serverKey: 0x01)
        let peer = PresenceDeviceID()
        try await withFixtureGate(fixture) {
            await fixture.center.start(accountID: accountA, deviceName: "iPhone")
            await eventually { await fixture.client.fetchSince.count == 1 }
            await fixture.center.settle()
            let before = await fixture.client.fetchKeyCalls

            // Ein anderes Gerät hat den Schlüssel gewechselt; sein Record ist mit dem neuen versiegelt.
            await fixture.client.setServerKey(TestKeys.record(0x02))
            let record = try fixture.foreignRecord(
                device: peer, activity: .downloading(accounts: ["acct-x"], startedAt: fixture.time.now), key: 0x02
            )
            await fixture.client.queueBatch([record])
            _ = await fixture.center.fetchNow(reason: .manual)

            #expect(await fixture.client.fetchKeyCalls == before + 1)
        }
        #expect(fixture.identity.key == Data(repeating: 0x02, count: 32))
        #expect((await fixture.snapshots()).last?.occupants.map(\.deviceID) == [peer.description])
        // Nur gelesen, nichts zu berichten: Ein nie aufgetretenes idle-Gerät bleibt still.
        #expect(await fixture.client.savedPresences.isEmpty)
    }

    // MARK: C3

    @Test func aStaleKeyIDRecordIsDroppedAfterASingleRefetch() async throws {
        let fixture = await PresenceFixture.make(localKey: 0x02, serverKey: 0x02)
        try await withFixtureGate(fixture) {
            await fixture.center.start(accountID: accountA, deviceName: "iPhone")
            await eventually { await fixture.client.fetchSince.count == 1 }
            await fixture.center.settle()
            let before = await fixture.client.fetchKeyCalls

            // Ein Record aus dem alten Schlüssel: Das andere Gerät hat noch nicht nachgezogen.
            let stale = try fixture.foreignRecord(
                activity: .downloading(accounts: ["acct-x"], startedAt: fixture.time.now), key: 0x01
            )
            await fixture.client.queueBatch([stale])
            _ = await fixture.center.fetchNow(reason: .manual)
            #expect(await fixture.client.fetchKeyCalls == before + 1)

            // Keine Schleife: ein weiterer, leerer Abruf holt den Schlüssel nicht erneut.
            _ = await fixture.center.fetchNow(reason: .manual)
            #expect(await fixture.client.fetchKeyCalls == before + 1)
        }
        #expect((await fixture.snapshots()).last?.occupants.isEmpty == true)
        #expect(fixture.identity.key == Data(repeating: 0x02, count: 32))
    }

    // MARK: C4

    @Test func aMissingZoneRebuildsZoneKeyAndTokenAndPublishesAnEmptySnapshot() async throws {
        let fixture = await PresenceFixture.make(
            hasSingleConnection: true, localKey: 0x01, serverKey: 0x01, randomKeys: [0x03]
        )
        let peer = PresenceDeviceID()
        try await withFixtureGate(fixture) {
            await fixture.center.start(accountID: accountA, deviceName: "iPhone")
            await eventually { await fixture.client.savedPresences.count == 1 }
            let record = try fixture.foreignRecord(
                device: peer, activity: .playing(accounts: ["acct-x"], startedAt: fixture.time.now), key: 0x01
            )
            await fixture.client.queueBatch([record])
            _ = await fixture.center.fetchNow(reason: .manual)
            #expect((await fixture.snapshots()).last?.occupants.count == 1)
            let zoneCallsBefore = await fixture.client.ensureZoneCalls
            let publishedBefore = (await fixture.snapshots()).count

            // Ein anderes Gerät setzt zurück: Zone und Schlüssel sind weg, der Abruf meldet es.
            await fixture.client.simulateRemoteReset()
            _ = await fixture.center.fetchNow(reason: .manual)

            #expect(await fixture.client.ensureZoneCalls > zoneCallsBefore)
            // Dazwischen wurde leer veröffentlicht, danach neu aufgebaut.
            let afterReset = Array((await fixture.snapshots()).dropFirst(publishedBefore))
            #expect(afterReset.contains { $0.occupants.isEmpty })
            #expect((await fixture.snapshots()).last?.occupants.isEmpty == true)
            // Der Wiederaufbau startet ohne Token.
            let lastSince = try #require(await fixture.client.fetchSince.last)
            #expect(lastSince == nil)
        }
        // Neuer Schlüssel auf dem Server und lokal, die eigene Präsenz mit ihm neu registriert.
        await eventually { await fixture.client.savedPresences.count == 2 }
        #expect(await fixture.client.serverKey == TestKeys.record(0x03))
        #expect(fixture.identity.key == Data(repeating: 0x03, count: 32))
        let keyIDs = await fixture.client.savedPresences.map(\.sealed.keyID)
        #expect(keyIDs == [PresenceKeyID.make(for: TestKeys.key(0x01)), PresenceKeyID.make(for: TestKeys.key(0x03))])
    }

    // MARK: C5

    @Test func anExpiredTokenRestartsFromScratchWithoutDuplicatingPeers() async throws {
        let fixture = await PresenceFixture.make(localKey: 0x01, serverKey: 0x01)
        let peer = PresenceDeviceID()
        let tokenOne = Data("t1".utf8)
        let tokenTwo = Data("t2".utf8)
        try await withFixtureGate(fixture) {
            await fixture.center.start(accountID: accountA, deviceName: "iPhone")
            await eventually { await fixture.client.fetchSince.count == 1 }
            await fixture.center.settle()

            let record = try fixture.foreignRecord(
                device: peer, activity: .downloading(accounts: ["acct-x"], startedAt: fixture.time.now), key: 0x01
            )
            await fixture.client.queueBatch([record], token: tokenOne)
            _ = await fixture.center.fetchNow(reason: .manual)
            #expect((await fixture.snapshots()).last?.occupants.count == 1)

            await fixture.client.queueFailure(.changeTokenExpired)
            await fixture.client.queueBatch([record], token: tokenTwo)
            _ = await fixture.center.fetchNow(reason: .manual)
        }
        let since = await fixture.client.fetchSince
        #expect(since == [nil, FakePresenceClient.defaultToken, tokenOne, nil])
        #expect((await fixture.snapshots()).last?.occupants.count == 1)
    }

    // MARK: C6

    @Test func overlappingTriggersRunOneFetchAndOneFollowUpWithIncreasingRevisions() async throws {
        let fixture = await PresenceFixture.make(localKey: 0x01, serverKey: 0x01)
        await withFixtureGate(fixture) {
            await fixture.client.holdNextFetch()
            await fixture.center.start(accountID: accountA, deviceName: "iPhone")
            await eventually { await fixture.client.isFetchHeld }

            // Push, Timer und Vordergrund feuern, während der erste Abruf noch läuft.
            let triggers = [FetchTrigger.push, .poll, .foreground].map { reason in
                Task { await fixture.center.fetchNow(reason: reason.reason) }
            }
            await eventually { await fixture.center.fetchFollowUp }
            await fixture.client.releaseHeldFetch()
            for trigger in triggers { _ = await trigger.value }
        }
        // Genau ein Abruf und ein Nachlauf — nicht vier.
        #expect(await fixture.client.fetchSince.count == 2)
        let revisions = (await fixture.snapshots()).map(\.revision)
        #expect(revisions.count == 2)
        #expect(zip(revisions, revisions.dropFirst()).allSatisfy { $0 < $1 })
    }

    private enum FetchTrigger {
        case push, poll, foreground
        var reason: PresenceFetchReason {
            switch self {
            case .push: .push
            case .poll: .poll
            case .foreground: .foreground
            }
        }
    }

    // MARK: C7

    @Test func rapidClaimChangesCoalesceIntoASingleWriteWithTheFinalState() async throws {
        let fixture = await PresenceFixture.make(localKey: 0x01, serverKey: 0x01)
        let first = PresenceClaim(accounts: ["acct-a"], startedAt: fixture.time.now)
        let final = PresenceClaim(accounts: ["acct-b"], startedAt: fixture.time.now.addingTimeInterval(1))
        await withFixtureGate(fixture) {
            await fixture.center.start(accountID: accountA, deviceName: "iPhone")
            await eventually { await fixture.client.fetchSince.count == 1 }
            await fixture.center.settle()

            await fixture.center.setOwnDownload(first)
            await fixture.center.setOwnDownload(nil)
            await fixture.center.setOwnDownload(final)
            #expect(await fixture.client.savedPresences.isEmpty)
            await fixture.time.advance(by: 1)
        }
        let payloads = try await fixture.writtenPayloads(key: 0x01)
        #expect(payloads.count == 1)
        #expect(payloads.first?.activity.download == final)
    }

    // MARK: C8

    @Test func aNonIdleActivityRenewsEveryTwoMinutesAndWritesIdleExactlyOnce() async throws {
        let fixture = await PresenceFixture.make(localKey: 0x01, serverKey: 0x01)
        let download = claim(fixture)
        await withFixtureGate(fixture) {
            await fixture.center.start(accountID: accountA, deviceName: "iPhone")
            await fixture.center.appBecameActive()
            await fixture.center.setOwnDownload(download)

            await fixture.time.advance(by: 1)
            #expect(await fixture.client.savedPresences.count == 1)
            await fixture.time.advance(by: 120)
            #expect(await fixture.client.savedPresences.count == 2)
            await fixture.time.advance(by: 120)
            #expect(await fixture.client.savedPresences.count == 3)

            await fixture.center.setOwnDownload(nil)
            await fixture.time.advance(by: 1)
            #expect(await fixture.client.savedPresences.count == 4)
            // Nach idle keine Erneuerung mehr.
            await fixture.time.advance(by: 600)
            #expect(await fixture.client.savedPresences.count == 4)
        }
        let payloads = try await fixture.writtenPayloads(key: 0x01)
        #expect(payloads.map { $0.activity.isIdle } == [false, false, false, true])
        #expect(zip(payloads, payloads.dropFirst()).allSatisfy { $0.revision < $1.revision })
        // Jede Revision wurde vor dem Save abgelegt.
        #expect(fixture.identity.revisionHistory == payloads.map(\.revision))
    }

    // MARK: B-860 PR 3a

    @Test func currentOccupancyReturnsTheLastPublishedSnapshotAndNilWithoutSession() async throws {
        let fixture = await PresenceFixture.make(localKey: 0x01, serverKey: 0x01)
        let peer = PresenceDeviceID()
        #expect(await fixture.center.currentOccupancy() == nil, "Vor dem Start gibt es keinen Stand.")
        try await withFixtureGate(fixture) {
            await fixture.center.start(accountID: accountA, deviceName: "iPhone")
            await eventually { await fixture.client.fetchSince.count == 1 }
            await fixture.center.settle()

            let record = try fixture.foreignRecord(
                device: peer, activity: .downloading(accounts: ["acct-x"], startedAt: fixture.time.now), key: 0x01
            )
            await fixture.client.queueBatch([record])
            _ = await fixture.center.fetchNow(reason: .manual)

            let current = await fixture.center.currentOccupancy()
            #expect(current != nil)
            #expect(current == (await fixture.snapshots()).last, "Genau die zuletzt veröffentlichte Aufnahme.")
            #expect(current?.occupants.map(\.deviceID) == [peer.description])

            await fixture.center.stop()
        }
        // Die leere Aufnahme nach dem Beenden ist kein Stand, auf den sich ein Hinweis stützen dürfte.
        #expect(await fixture.center.currentOccupancy() == nil)
    }
}
