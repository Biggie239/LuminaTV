import Foundation
import IPTVModels
import IPTVSync
import Testing
@testable import IPTVMetadata

/// Überholte Proben, die Schlüsselgeneration unter einem gleichzeitigen Reset und das
/// Verschwinden eines Schlüssels, den dieses Gerät nie gemerkt hatte. Übergabepunkte statt Wartezeit.
@Suite struct MDBListServiceRound3Tests {
    // MARK: - Überholte Probe

    @Test func anOvertakenProbeWithA429DoesNotBlockALaterConnect() async throws {
        let bed = try MDBListServiceBed()
        let latch = MDBListTestLatch()
        bed.transport.setReply { _ in MDBListScriptedTransport.status(429, retryAfter: 3_600) }
        bed.transport.setLatch(latch)

        // Alte Probe hängt im Netz; eine neuere Verbindung mit demselben Schlüssel gelingt inzwischen.
        let old = Task { await bed.service.connect(mdblistTestKey) }
        await latch.waitForArrivals(1)
        bed.transport.setLatch(nil)
        bed.transport.setReply(MDBListServiceBed.defaultReply)
        #expect(await bed.service.connect(mdblistTestKey) == .connected(username: "erfundener_nutzer"))

        // Jetzt liefert die alte Probe ihren 429.
        await latch.open()
        #expect(await old.value == .superseded)

        // Er darf weder ein erneutes Verbinden sperren noch als Pause erscheinen.
        #expect(await bed.service.connect(mdblistTestKey) == .connected(username: "erfundener_nutzer"))
        guard case .connected(_, _, let pausedUntil, _) = await bed.service.status() else {
            Issue.record("verbunden erwartet")
            return
        }
        #expect(pausedUntil == nil)
    }

    @Test func anOvertakenProbeDoesNotReachTheNetworkOnceItGetsASlot() async throws {
        let bed = try MDBListServiceBed.keyed()
        let latch = MDBListTestLatch()
        bed.transport.setLatch(latch)
        // Beide Plätze belegen.
        let first = Task { await bed.service.gateTitle(id: 1) }
        let second = Task { await bed.service.gateTitle(id: 2) }
        await latch.waitForArrivals(2)

        // Eine Probe wartet auf einen Platz; währenddessen wird getrennt.
        let probe = Task { await bed.service.connect(mdblistOtherTestKey) }
        #expect(await mdblistEventually { await bed.service.waitingCount == 1 })
        #expect(await bed.service.disconnect() == .disconnected)
        await latch.open()
        _ = await first.value
        _ = await second.value

        #expect(await probe.value == .superseded)
        #expect(bed.transport.accountCalls == 0)
    }

    // MARK: - Generation unter gleichzeitigem Reset

    @Test func aResetStartingRightAfterTheKeychainSaveDoesNotSwallowTheGeneration() async throws {
        let bed = try MDBListServiceBed()
        let quiesce = ActivityQuiesce()
        let engaged = MDBListCallCounter()
        bed.keychain.onSave = {
            // Der Reset setzt die Sperre, während der zugelassene Abschnitt noch läuft, und wartet auf ihn.
            Thread.detachNewThread {
                _ = engaged.next()
                quiesce.engage()
            }
            while quiesce.blockReason == nil { usleep(100) }
        }

        let outcome = await ActivityQuiesce.$current.withValue(quiesce) {
            await bed.service.connect(mdblistTestKey)
        }
        bed.keychain.onSave = nil

        #expect(engaged.value == 1)
        #expect(outcome == .connected(username: "erfundener_nutzer"))
        #expect(bed.keychain.text == mdblistTestKey)
        #expect(bed.generation == 1, "die Generation steigt verbindlich mit dem gespeicherten Schlüssel")
        #expect(bed.lastSeen == MDBListKeyConfiguration.fingerprint(of: mdblistTestKey))
        quiesce.release()
    }

    // MARK: - Schlüssel, den dieses Gerät nie gemerkt hatte

    @Test func aKeyThatVanishesBeforeItWasEverReconciledStillLeavesNoRowsBehind() async throws {
        // Ein über iCloud eingetroffener Schlüssel; dieses Gerät hat noch keinen Abgleich gemacht.
        let bed = try MDBListServiceBed.keyed()
        #expect(bed.lastSeen == nil)
        _ = try await bed.service.refreshed(tmdbID: 603, mediaType: .movie, releaseYear: 1999, quality: .trusted)
        #expect(try bed.rowCount() == 1)

        // Der Schlüssel verschwindet wieder; der Abgleich bestätigt die Abwesenheit.
        bed.keychain.put(nil)
        await bed.service.reconcile()
        #expect(try bed.rowCount() == 0)
        #expect(!bed.isCleanupPending)

        // Wiederverbinden zeigt keine alten Zeilen.
        bed.keychain.put(mdblistTestKey)
        #expect(await bed.service.stored(tmdbID: 603, mediaType: .movie, quality: .trusted) == nil)
    }

    @Test func aConfirmedAbsenceWithoutAnyLocalStateChangesNothing() async throws {
        let bed = try MDBListServiceBed()
        await bed.service.reconcile()
        #expect(bed.generation == 0)
        #expect(!bed.isCleanupPending)
    }
}
