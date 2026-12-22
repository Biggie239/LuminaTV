// Sitzung, Reset-Sperre, Konto und Aufräumen des Präsenzdienstes (B-860 PR 2b, Entwurf Abschnitt 7;
// C1 bis C8 stehen in `PresenceCenterTests.swift`).
//
// Namensliste (jede Zeile ein Test dieser Suite):
//   C9  anEngagedResetGateSuppressesEveryWriteAndStopsTheLoops
//   C10 anAccountChangeDropsTokenAndPeersButKeepsTheDeviceID
//   C11 aFetchFinishingAfterStopPublishesNothing
//       aFetchFromAnEndedSessionNeverLeaksIntoTheNextSession   (Ergänzung zu C11)
//   C12 withoutAnyKeyTheCenterStaysSilentAndRetriesOnTheNextTrigger
//   C13 staleRecordsAreDeletedOnceAfterAFullFetchAndNeverTheOwnOne
//   C14 theSnapshotMapsEveryClaimToAnOccupantWithItsOwnStart
//   C15 registrationWritesIdleOnceOnlyWhenASingleConnectionAccountExists
import CryptoKit
import Foundation
import Testing
import IPTVModels
import IPTVPresence
@testable import IPTVPresenceCloud

@Suite(.serialized) struct PresenceCenterSessionTests {
    private let accountA = "acct-a"

    // MARK: C9

    @Test func anEngagedResetGateSuppressesEveryWriteAndStopsTheLoops() async throws {
        // Sperre vor dem Start: Es entsteht nicht einmal eine Kennung, geschweige denn ein Aufruf.
        let closed = await PresenceFixture.make(hasSingleConnection: true, localKey: 0x01, serverKey: 0x01)
        closed.quiesce.engage(.resetInProgress)
        await withFixtureGate(closed) {
            await closed.center.setOwnDownload(PresenceClaim(accounts: ["acct-a"], startedAt: closed.time.now))
            await closed.center.start(accountID: accountA, deviceName: "iPhone")
            #expect(await closed.center.fetchNow(reason: .manual) == .skipped)
            await closed.time.advance(by: 300)
        }
        #expect(closed.identity.totalWrites == 0)
        #expect(await closed.client.totalCalls == 0)

        // Sperre mitten im Betrieb: Danach schreibt nichts mehr, die Schleifen enden.
        let open = await PresenceFixture.make(hasSingleConnection: true, localKey: 0x01, serverKey: 0x01)
        await withFixtureGate(open) {
            await open.center.start(accountID: accountA, deviceName: "iPhone")
            await open.center.appBecameActive()
            await open.center.setOwnDownload(PresenceClaim(accounts: ["acct-a"], startedAt: open.time.now))
            await open.time.advance(by: 125)
            let writes = await open.client.savedPresences.count
            #expect(writes >= 2)
            let calls = await open.client.totalCalls
            let identityWrites = open.identity.totalWrites

            open.quiesce.engage(.resetInProgress)
            await open.time.advance(by: 600)
            #expect(await open.client.totalCalls == calls)
            #expect(open.identity.totalWrites == identityWrites)

            await open.center.cancelInFlightWork()
            await open.time.settle()
            #expect(open.time.pendingSleepers == 0)
            #expect(await open.center.fetchNow(reason: .manual) == .skipped)
        }
    }

    // MARK: C10

    @Test func anAccountChangeDropsTokenAndPeersButKeepsTheDeviceID() async throws {
        let fixture = await PresenceFixture.make(localKey: 0x01, serverKey: 0x01)
        let peer = PresenceDeviceID()
        try await withFixtureGate(fixture) {
            await fixture.center.start(accountID: "acct-a", deviceName: "iPhone")
            await eventually { await fixture.client.fetchSince.count == 1 }
            await fixture.center.settle()
            let record = try fixture.foreignRecord(
                device: peer, activity: .downloading(accounts: ["acct-x"], startedAt: fixture.time.now), key: 0x01
            )
            await fixture.client.queueBatch([record], token: Data("a-token".utf8))
            _ = await fixture.center.fetchNow(reason: .manual)
            #expect((await fixture.snapshots()).last?.occupants.count == 1)
        }
        let device = try #require(fixture.identity.deviceID)
        let fetchesBefore = await fixture.client.fetchSince.count

        await withFixtureGate(fixture) {
            await fixture.center.start(accountID: "acct-b", deviceName: "iPhone")
            await eventually { await fixture.client.fetchSince.count > fetchesBefore }
            await fixture.center.settle()
        }

        // Die erste Abfrage des neuen Kontos beginnt ohne Token, die Tabelle ist leer.
        #expect(await fixture.client.fetchSince[fetchesBefore] == nil)
        #expect((await fixture.snapshots()).last?.occupants.isEmpty == true)
        // Die Kennung ist die Installation, nicht das Konto.
        #expect(fixture.identity.deviceID == device)
        #expect(fixture.identity.deviceWrites == 1)
        #expect((await fixture.snapshots()).last?.ownDeviceID == device.description)
    }

    // MARK: C11

    @Test func aFetchFinishingAfterStopPublishesNothing() async throws {
        let fixture = await PresenceFixture.make(hasSingleConnection: true, localKey: 0x01, serverKey: 0x01)
        let peer = PresenceDeviceID()
        try await withFixtureGate(fixture) {
            let record = try fixture.foreignRecord(
                device: peer, activity: .playing(accounts: ["acct-x"], startedAt: fixture.time.now), key: 0x01
            )
            await fixture.client.queueBatch([record])
            await fixture.client.holdNextFetch()
            await fixture.center.start(accountID: accountA, deviceName: "iPhone")
            await eventually { await fixture.client.isFetchHeld }

            await fixture.center.stop()
            let publishedAtStop = (await fixture.snapshots()).count
            let callsAtStop = await fixture.client.totalCalls
            await fixture.client.releaseHeldFetch()
            await fixture.time.advance(by: 5)
            await fixture.center.settle()

            // Nichts veröffentlicht, nichts geschrieben, keine Registrierung nachgeholt.
            #expect((await fixture.snapshots()).count == publishedAtStop)
            #expect((await fixture.snapshots()).allSatisfy { $0.occupants.isEmpty })
            #expect(await fixture.client.totalCalls == callsAtStop)
        }
    }

    /// Ergänzung zu C11: Ein Abruf der **beendeten** Sitzung darf auch dann nichts in die nächste
    /// tragen, wenn sie schon läuft — die Epoche, nicht „gerade nicht aktiv“, entscheidet.
    @Test func aFetchFromAnEndedSessionNeverLeaksIntoTheNextSession() async throws {
        let fixture = await PresenceFixture.make(localKey: 0x01, serverKey: 0x01)
        let peer = PresenceDeviceID()
        await withFixtureGate(fixture) {
            let record = (try? fixture.foreignRecord(
                device: peer, activity: .playing(accounts: ["acct-x"], startedAt: fixture.time.now), key: 0x01
            ))
            await fixture.client.holdNextFetch(returning: PresenceChangeBatch(
                records: record.map { [$0] } ?? [], token: Data("old".utf8)
            ))
            await fixture.center.start(accountID: accountA, deviceName: "iPhone")
            await eventually { await fixture.client.isFetchHeld }
            await fixture.center.stop()

            // Die nächste Sitzung läuft sofort und sauber durch (ihr Abruf ist nicht angehalten).
            await fixture.center.start(accountID: accountA, deviceName: "iPhone")
            await eventually { await fixture.client.fetchSince.count == 2 }
            await fixture.center.settle()
            await fixture.client.releaseHeldFetch()
            await fixture.center.settle()

            // Ein weiterer Abruf der neuen Sitzung würde ein eingeschlepptes Gerät sichtbar machen.
            _ = await fixture.center.fetchNow(reason: .manual)
        }
        #expect((await fixture.snapshots()).last?.occupants.isEmpty == true)
        let since = await fixture.client.fetchSince
        // Der neue Abruf begann ohne Token; das Token des alten kam nie an.
        #expect(since.contains(Data("old".utf8)) == false)
    }

    // MARK: C12

    @Test func withoutAnyKeyTheCenterStaysSilentAndRetriesOnTheNextTrigger() async throws {
        let fixture = await PresenceFixture.make(hasSingleConnection: true, randomKeys: [0x05])
        await fixture.client.setFetchKeyError(.transient(retryAfter: nil))
        await withFixtureGate(fixture) {
            await fixture.center.start(accountID: accountA, deviceName: "iPhone")
            await fixture.center.settle()
            _ = await fixture.center.fetchNow(reason: .manual)

            // Kein Schlüssel, Server nicht erreichbar: nichts gelesen, nichts geschrieben, nichts erzeugt.
            #expect(await fixture.client.fetchSince.isEmpty)
            #expect(await fixture.client.saveKeyCalls == 0)
            #expect(await fixture.client.savedPresences.isEmpty)
            #expect(fixture.identity.keyWrites == 0)

            // Der Server ist wieder da (und leer): Der nächste Anlass versucht es erneut.
            await fixture.client.setFetchKeyError(nil)
            _ = await fixture.center.fetchNow(reason: .manual)
        }
        #expect(await fixture.client.saveKeyCalls == 1)
        #expect(await fixture.client.fetchSince.count == 1)
        await eventually { await fixture.client.savedPresences.count == 1 }
        #expect(fixture.identity.key == Data(repeating: 0x05, count: 32))
    }

    // MARK: C13

    @Test func staleRecordsAreDeletedOnceAfterAFullFetchAndNeverTheOwnOne() async throws {
        let own = PresenceDeviceID()
        let fixture = await PresenceFixture.make(localKey: 0x01, serverKey: 0x01, deviceID: own)
        let fresh = PresenceDeviceID()
        let oldOne = PresenceDeviceID()
        let oldTwo = PresenceDeviceID()
        let oldThree = PresenceDeviceID()
        let forty: TimeInterval = 40 * 24 * 3600
        let idle = PresenceActivity.idle

        try await withFixtureGate(fixture) {
            // Der erste Abruf der Sitzung ist ein Vollabruf mit frischem, altem und dem eigenen alten Record.
            await fixture.client.queueBatch([
                try fixture.foreignRecord(device: fresh, activity: idle, key: 0x01),
                try fixture.foreignRecord(device: oldOne, activity: idle, key: 0x01, modifiedAgo: forty),
                try fixture.foreignRecord(device: own, activity: idle, key: 0x01, modifiedAgo: forty)
            ])
            await fixture.center.start(accountID: accountA, deviceName: "iPhone")
            await eventually { await fixture.client.deleteCalls.count == 1 }
            #expect(await fixture.client.deleteCalls == [[oldOne.description]])

            // Ein Delta-Abruf mit einem weiteren alten Record räumt nicht (einmal je Sitzung, nur Vollabruf).
            await fixture.client.queueBatch([try fixture.foreignRecord(
                device: oldTwo, activity: idle, key: 0x01, modifiedAgo: forty
            )])
            _ = await fixture.center.fetchNow(reason: .manual)
            #expect(await fixture.client.deleteCalls.count == 1)

            // Eine neue Sitzung beginnt wieder mit einem Vollabruf und räumt wieder auf.
            await fixture.center.stop()
            await fixture.client.queueBatch([try fixture.foreignRecord(
                device: oldThree, activity: idle, key: 0x01, modifiedAgo: forty
            )])
            await fixture.center.start(accountID: accountA, deviceName: "iPhone")
            await eventually { await fixture.client.deleteCalls.count == 2 }
        }
        #expect(await fixture.client.deleteCalls == [[oldOne.description], [oldThree.description]])
    }

    // MARK: C14

    @Test func theSnapshotMapsEveryClaimToAnOccupantWithItsOwnStart() async throws {
        let fixture = await PresenceFixture.make(localKey: 0x01, serverKey: 0x01)
        let peer = PresenceDeviceID()
        let playbackStart = fixture.time.now.addingTimeInterval(-600)
        let downloadStart = fixture.time.now.addingTimeInterval(-60)
        let activity = PresenceActivity(
            playback: PresenceClaim(accounts: ["acct-a"], startedAt: playbackStart),
            download: PresenceClaim(accounts: ["acct-b", "acct-c"], startedAt: downloadStart)
        )
        let record = try fixture.foreignRecord(device: peer, name: "iPad", activity: activity, key: 0x01)
        await withFixtureGate(fixture) {
            await fixture.client.queueBatch([record])
            await fixture.center.start(accountID: accountA, deviceName: "iPhone")
            await eventually { await fixture.snapshots().last?.occupants.isEmpty == false }
        }

        let snapshot = try #require((await fixture.snapshots()).last)
        #expect(snapshot.occupants.count == 3)
        let expires = record.serverModified.addingTimeInterval(PresenceProtocol.validity)
        let byAccount = Dictionary(uniqueKeysWithValues: snapshot.occupants.map { ($0.account, $0) })
        #expect(byAccount["acct-a"]?.kind == .playback)
        #expect(byAccount["acct-a"]?.startedAt == playbackStart)
        #expect(byAccount["acct-b"]?.kind == .download)
        #expect(byAccount["acct-b"]?.startedAt == downloadStart)
        #expect(byAccount["acct-c"]?.startedAt == downloadStart)
        for occupant in snapshot.occupants {
            #expect(occupant.deviceID == peer.description)
            #expect(occupant.deviceName == "iPad")
            #expect(occupant.expiresAt == expires)
        }
    }

    // MARK: C15

    @Test func registrationWritesIdleOnceOnlyWhenASingleConnectionAccountExists() async throws {
        // Ohne Grenze-1-Konto bleibt das Gerät still, auch über mehrere Abrufe.
        let without = await PresenceFixture.make(hasSingleConnection: false, localKey: 0x01, serverKey: 0x01)
        await withFixtureGate(without) {
            await without.center.start(accountID: accountA, deviceName: "iPhone")
            await without.center.settle()
            _ = await without.center.fetchNow(reason: .manual)
            _ = await without.center.fetchNow(reason: .manual)
        }
        #expect(await without.client.savedPresences.isEmpty)

        // Mit Konto: genau eine idle-Meldung je Sitzung.
        let with = await PresenceFixture.make(hasSingleConnection: true, localKey: 0x01, serverKey: 0x01)
        await withFixtureGate(with) {
            await with.center.start(accountID: accountA, deviceName: "iPhone")
            await eventually { await with.client.savedPresences.count == 1 }
            _ = await with.center.fetchNow(reason: .manual)
            _ = await with.center.fetchNow(reason: .manual)
            #expect(await with.client.savedPresences.count == 1)

            await with.center.stop()
            await with.center.start(accountID: accountA, deviceName: "iPhone")
            await eventually { await with.client.savedPresences.count == 2 }
        }
        let payloads = try await with.writtenPayloads(key: 0x01)
        #expect(payloads.allSatisfy { $0.activity.isIdle })
    }
}
