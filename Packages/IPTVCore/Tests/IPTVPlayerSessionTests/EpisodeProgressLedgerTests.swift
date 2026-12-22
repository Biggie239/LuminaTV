import Foundation
import SwiftData
import Testing
import IPTVModels
import IPTVPlayback
import IPTVSync
@testable import IPTVPlayerSession

/// B-907 PR 3 (Schreibordnung „gesehen“): Siegel und Reihenfolge des Fortschrittsbuchs.
///
/// Vertrag aus dem Repository: `record` mit bekannter Dauer unter 95 % setzt `finished = false` (reaktiviert),
/// ab 95 % `true`; `markFinished` setzt `finished = true` und lässt die Position der bestehenden Zeile stehen.
@MainActor
@Suite("EpisodeProgressLedger")
struct EpisodeProgressLedgerTests {
    @MainActor
    private struct Fixture {
        let container: ModelContainer
        let source: SourceSnapshot
        let item: PlayableItem
        let ledger: EpisodeProgressLedger
        let chain = EpisodeProgressChain()

        init(withSource: Bool = true) throws {
            container = try makeSessionContainer()
            source = makeSessionSource()
            try seedSessionSource(source, in: container)
            item = sessionItem(streamID: "ep-1", title: "Folge 1", kind: .series, sourceID: source.id)
            ledger = EpisodeProgressLedger(
                item: item, sourceID: withSource ? source.id : nil, container: container, chain: chain
            )
        }

        func rows() throws -> [WatchProgress] {
            try ModelContext(container).fetch(FetchDescriptor<WatchProgress>())
        }
    }

    private static func time(_ position: Double) -> PlaybackTime {
        PlaybackTime(position: position, duration: 2_700)
    }

    @Test("record, finish, record: gesehen bleibt, die Position stammt aus dem ersten Stand")
    func recordFinishRecordKeepsSeenWithTheFirstPosition() async throws {
        let fixture = try Fixture()
        fixture.ledger.record(Self.time(100))
        fixture.ledger.finish()
        fixture.ledger.record(Self.time(200))
        await fixture.ledger.flush()

        let rows = try fixture.rows()
        #expect(rows.count == 1)
        #expect(rows.first?.finished == true)
        // markFinished lässt die Position der bestehenden Zeile stehen; der Stand 200 wurde verworfen.
        #expect(rows.first?.positionSeconds == 100)
        #expect(fixture.ledger.isSealed)
    }

    @Test("finish, reactivate, record: nicht mehr gesehen, neue Position")
    func finishReactivateRecordIsNotSeenWithTheNewPosition() async throws {
        let fixture = try Fixture()
        fixture.ledger.record(Self.time(100))
        fixture.ledger.finish()
        fixture.ledger.reactivate()
        fixture.ledger.record(Self.time(200))
        await fixture.ledger.flush()

        let rows = try fixture.rows()
        #expect(rows.count == 1)
        #expect(rows.first?.finished == false)
        #expect(rows.first?.positionSeconds == 200)
        #expect(!fixture.ledger.isSealed)
    }

    @Test("finish zweimal schreibt genau eine Zeile")
    func finishTwiceWritesOneRow() async throws {
        let fixture = try Fixture()
        fixture.ledger.finish()
        fixture.ledger.finish()
        await fixture.ledger.flush()

        let rows = try fixture.rows()
        #expect(rows.count == 1)
        #expect(rows.first?.finished == true)
    }

    @Test("ohne Quelle schreibt das Buch nichts")
    func recordWithoutSourceWritesNothing() async throws {
        let fixture = try Fixture(withSource: false)
        fixture.ledger.record(Self.time(100))
        fixture.ledger.finish()
        fixture.ledger.reactivate()
        await fixture.ledger.flush()

        #expect(try fixture.rows().isEmpty)
    }

    @Test("Nachfolge: das neue Buch wartet auf das Ausstehende des alten — gesehen, dann reaktiviert")
    func aSuccessorWaitsForThePendingWorkOfItsPredecessor() async throws {
        let fixture = try Fixture()
        let gate = SessionTestSignal()
        fixture.chain.enqueue { await gate.wait() }
        fixture.ledger.finish()
        let successor = EpisodeProgressLedger(
            item: fixture.item, sourceID: fixture.source.id, container: fixture.container, chain: fixture.chain
        )
        successor.reactivate()
        let flushed = Task { @MainActor in await successor.flush() }
        await sessionDrain()
        #expect(try fixture.rows().isEmpty)

        await gate.open()
        await flushed.value
        // Ohne Nachfolge liefe `reactivate` vor dem alten „gesehen“ — danach stünde wieder „gesehen“.
        let rows = try fixture.rows()
        #expect(rows.count == 1)
        #expect(rows.first?.finished == false)
    }
}
