import Foundation
import Testing
import IPTVPresence
@testable import IPTVPresenceCloud

/// B-860 PR 2c: Buch der eigenen Wiedergabe-Sperren (P5–P7).
@Suite("PlaybackPresenceLedger – eigene Wiedergabe-Meldung")
struct PlaybackPresenceLedgerTests {
    typealias Fixture = PresenceOccupancySnapshotTests
    static let t0 = Fixture.now

    @Test("P5: die erste Sperre setzt den Start, die zweite ändert nichts, die letzte Freigabe räumt die Meldung")
    func theFirstHoldSetsStartedAtAndTheLastReleaseClearsTheClaim() {
        var ledger = PlaybackPresenceLedger()
        #expect(ledger.claim == nil)
        #expect(ledger.begin(account: "a", now: Self.t0) == Self.t0)
        #expect(ledger.begin(account: "a", now: Self.t0.addingTimeInterval(50)) == Self.t0)
        #expect(ledger.claim == PresenceClaim(accounts: ["a"], startedAt: Self.t0))

        ledger.end(account: "a")
        #expect(ledger.claim == PresenceClaim(accounts: ["a"], startedAt: Self.t0))
        ledger.end(account: "a")
        #expect(ledger.claim == nil)
        #expect(ledger.isEmpty)
        // Ein überzähliges Ende ist wirkungslos.
        ledger.end(account: "a")
        #expect(ledger.claim == nil)
    }

    @Test("P6: eine Übernahme beginnt nie vor dem Start des Verdrängers")
    func aTakeoverStartIsNeverEarlierThanTheDisplacingForeignStart() {
        var ledger = PlaybackPresenceLedger()
        ledger.begin(account: "a", now: Self.t0)
        // Das andere Gerät geht 100 s vor: sein Start liegt in unserer Zukunft.
        let foreignStart = Self.t0.addingTimeInterval(100)
        let snapshot = Fixture.snapshot([Fixture.occupant(account: "a", startedAt: foreignStart)])
        #expect(ledger.displacements(in: snapshot, now: Self.t0)["a"]?.startedAt == foreignStart)

        ledger.end(account: "a")
        let takeover = ledger.begin(account: "a", now: Self.t0.addingTimeInterval(5))
        #expect(takeover == foreignStart.addingTimeInterval(PlaybackPresenceLedger.takeoverMargin))
        // Mit dieser Startzeit verdrängt das fremde Gerät uns nicht mehr.
        #expect(ledger.displacements(in: snapshot, now: Self.t0).isEmpty)
        // Die Untergrenze ist verbraucht; eine spätere Sperre nimmt wieder die Uhr.
        ledger.end(account: "a")
        let later = Self.t0.addingTimeInterval(500)
        #expect(ledger.begin(account: "a", now: later) == later)
    }

    @Test("P7: ohne eigene Konten keine Verdrängung; bei mehreren Treffern gewinnt der späteste")
    func aSnapshotWithoutOurAccountsYieldsNothingAndTheLatestOfSeveralWins() {
        var ledger = PlaybackPresenceLedger()
        let foreign = Fixture.occupant(account: "a", startedAt: Self.t0.addingTimeInterval(10))
        #expect(ledger.displacements(in: Fixture.snapshot([foreign]), now: Self.t0).isEmpty)

        ledger.begin(account: "a", now: Self.t0)
        let other = PresenceOccupant(
            account: "a", kind: .playback,
            deviceID: "00000000-0000-0000-0000-0000000000CC", deviceName: "Apple TV",
            startedAt: Self.t0.addingTimeInterval(40), expiresAt: Self.t0.addingTimeInterval(300)
        )
        let snapshot = Fixture.snapshot([foreign, other])
        #expect(ledger.displacements(in: snapshot, now: Self.t0)["a"] == other)
        // Konten, auf denen wir nichts halten, tauchen nie auf.
        let unrelated = Fixture.snapshot([Fixture.occupant(account: "z", startedAt: Self.t0.addingTimeInterval(10))])
        #expect(ledger.displacements(in: unrelated, now: Self.t0).isEmpty)
    }

    /// Gerät A hält X seit 100 und startet Y bei 300; Gerät B spielt Y seit 200. Nach dem Austausch
    /// der **tatsächlichen** (abgeflachten) Claims gibt es auf Y genau einen Gewinner (A, später); X bleibt unberührt.
    @Test("Zwei Ledger: bei zwei Konten und versetzten Starts gibt es auf dem gemeinsamen Konto genau einen Gewinner")
    func twoLedgersWithTwoAccountsYieldExactlyOneWinnerOnTheSharedAccount() {
        let idA = PresenceDeviceID(UUID(uuidString: "00000000-0000-0000-0000-0000000000AA")!)
        let idB = PresenceDeviceID(UUID(uuidString: "00000000-0000-0000-0000-0000000000BB")!)
        func at(_ seconds: TimeInterval) -> Date { Self.t0.addingTimeInterval(seconds) }
        var ledgerA = PlaybackPresenceLedger()
        var ledgerB = PlaybackPresenceLedger()
        ledgerA.begin(account: "X", now: at(100))
        ledgerA.begin(account: "Y", now: at(300))
        ledgerB.begin(account: "Y", now: at(200))

        func snapshot(
            own: PresenceDeviceID, foreign: PresenceDeviceID, name: String, claim: PresenceClaim?
        ) -> PresenceOccupancySnapshot {
            let payload = PresencePayload(
                deviceID: foreign, deviceName: name,
                activity: PresenceActivity(playback: claim), revision: 1
            )
            var table = PeerTable(ownDeviceID: own)
            table.upsert(payload, source: .local(receivedAt: Self.t0))
            return PresenceOccupancySnapshot(
                ownDeviceID: own.description,
                occupants: PresenceOccupancyFlattening.occupants(from: table.activePeers(now: Self.t0)),
                observedAt: Self.t0, revision: 1
            )
        }
        let seenByA = snapshot(own: idA, foreign: idB, name: "B", claim: ledgerB.claim)
        let seenByB = snapshot(own: idB, foreign: idA, name: "A", claim: ledgerA.claim)
        let displacedA = ledgerA.displacements(in: seenByA, now: Self.t0)
        let displacedB = ledgerB.displacements(in: seenByB, now: Self.t0)

        #expect(displacedA.isEmpty, "A startete Y später und weicht nicht.")
        #expect(displacedB.keys.sorted() == ["Y"], "B weicht auf Y; X betrifft B nicht.")
        #expect(displacedB["Y"]?.startedAt == at(300))
    }
}
