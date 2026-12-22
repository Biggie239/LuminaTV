import Foundation
import SwiftData
import Testing
import IPTVModels
import IPTVPlayback
import IPTVSync
@testable import IPTVPlayerSession

/// B-907 PR 3: die eine Schreibkette je Sitzung und ihre Fortsetzentscheidung im Speicher.
@MainActor
@Suite("EpisodeProgressChain")
struct EpisodeProgressChainTests {
    @MainActor
    private struct Fixture {
        let container: ModelContainer
        let source: SourceSnapshot
        let item: PlayableItem
        let chain = EpisodeProgressChain()
        let first: EpisodeProgressLedger
        let key: EpisodeKey

        init() throws {
            container = try makeSessionContainer()
            source = makeSessionSource()
            try seedSessionSource(source, in: container)
            item = sessionItem(streamID: "ep-1", title: "Folge 1", kind: .series, sourceID: source.id)
            first = EpisodeProgressLedger(item: item, sourceID: source.id, container: container, chain: chain)
            key = EpisodeKey(item)
        }

        /// Ein weiteres Buch derselben Folge an derselben Kette (Neustart).
        func successor() -> EpisodeProgressLedger {
            EpisodeProgressLedger(item: item, sourceID: source.id, container: container, chain: chain)
        }

        func rows() throws -> [WatchProgress] {
            try ModelContext(container).fetch(FetchDescriptor<WatchProgress>())
        }
    }

    private static func time(_ position: Double) -> PlaybackTime {
        PlaybackTime(position: position, duration: 2_700)
    }

    @Test("Reihenfolge über zwei Bücher: gesehen, Neustart, reactivate ergibt nicht gesehen")
    func seenThenRestartThenReactivateEndsUnseen() async throws {
        let fixture = try Fixture()
        let gate = SessionTestSignal()
        fixture.chain.enqueue { await gate.wait() }
        fixture.first.record(Self.time(100))
        fixture.first.finish()
        let successor = fixture.successor()
        successor.reactivate()
        await sessionDrain()
        #expect(try fixture.rows().isEmpty)

        await gate.open()
        await fixture.chain.flush()
        let rows = try fixture.rows()
        #expect(rows.count == 1)
        #expect(rows.first?.finished == false)
    }

    @Test("der Eintrag steht bis zum Schreiben und verschwindet danach; die Revision zählt jeden Stand")
    func theEntryLivesUntilItIsWritten() async throws {
        let fixture = try Fixture()
        let gate = SessionTestSignal()
        fixture.chain.enqueue { await gate.wait() }
        #expect(fixture.chain.unsavedResume(for: fixture.key) == nil)
        #expect(fixture.chain.revision(for: fixture.key) == 0)

        fixture.first.record(Self.time(600))
        #expect(fixture.chain.unsavedResume(for: fixture.key) == .position(600))
        #expect(fixture.chain.revision(for: fixture.key) == 1)

        await gate.open()
        await fixture.chain.flush()
        #expect(fixture.chain.unsavedResume(for: fixture.key) == nil)
        #expect(fixture.chain.latestDecision(for: fixture.key) == .position(600))
        #expect(try fixture.rows().first?.positionSeconds == 600)
    }

    @Test("E, D, E: das Schreiben eines älteren Stands räumt den neueren nicht ab")
    func anOlderWriteNeverClearsANewerEntry() async throws {
        let fixture = try Fixture()
        let middle = SessionTestSignal()
        fixture.first.record(Self.time(600))
        fixture.chain.enqueue { await middle.wait() }
        fixture.first.record(Self.time(900))
        await sessionWaitUntil("der erste Stand ist geschrieben") { (try? fixture.rows().first?.positionSeconds) == 600 }
        await sessionDrain()
        // Der erste Stand ist geschrieben, der zweite steht noch aus: Sein Eintrag bleibt.
        #expect(fixture.chain.unsavedResume(for: fixture.key) == .position(900))

        await middle.open()
        await fixture.chain.flush()
        #expect(fixture.chain.unsavedResume(for: fixture.key) == nil)
        #expect(try fixture.rows().first?.positionSeconds == 900)
    }

    @Test("E, D, E über gesehen: die jüngste Entscheidung gilt, zuletzt die Position nach dem Replay")
    func theLatestDecisionWinsAcrossFinishAndReplay() async throws {
        let fixture = try Fixture()
        let gate = SessionTestSignal()
        fixture.chain.enqueue { await gate.wait() }
        fixture.first.record(Self.time(600))
        fixture.first.finish()
        #expect(fixture.chain.unsavedResume(for: fixture.key) == .noResume)
        fixture.first.reactivate()
        fixture.first.record(Self.time(900))
        #expect(fixture.chain.unsavedResume(for: fixture.key) == .position(900))

        await gate.open()
        await fixture.chain.flush()
        let rows = try fixture.rows()
        #expect(rows.first?.finished == false)
        #expect(rows.first?.positionSeconds == 900)
    }

    @Test("nach gesehen heißt der Eintrag ausdrücklich „von vorn“ und ist damit nicht „kein Eintrag“")
    func noResumeAfterFinishDiffersFromNoEntry() async throws {
        let fixture = try Fixture()
        let gate = SessionTestSignal()
        fixture.chain.enqueue { await gate.wait() }
        fixture.first.finish()
        let entry = fixture.chain.unsavedResume(for: fixture.key)
        #expect(entry == .noResume)
        #expect(entry != nil)
        #expect(entry?.position == nil)

        await gate.open()
        await fixture.chain.flush()
        #expect(fixture.chain.unsavedResume(for: fixture.key) == nil)
        #expect(fixture.chain.latestDecision(for: fixture.key) == .noResume)
    }

    @Test("Replay: nach gesehen und reactivate gilt der neue Stand")
    func replayAfterFinishLeavesThePositionAgain() async throws {
        let fixture = try Fixture()
        fixture.first.finish()
        fixture.first.reactivate()
        fixture.first.record(Self.time(300))
        #expect(fixture.chain.unsavedResume(for: fixture.key) == .position(300))
        await fixture.chain.flush()
        #expect(try fixture.rows().first?.finished == false)
        #expect(try fixture.rows().first?.positionSeconds == 300)
    }

    @Test("ein fehlgeschlagenes Schreiben (der Schreiber verschluckt den Fehler) entfernt den Eintrag ebenso")
    func aFailedWriteRemovesTheEntryToo() async throws {
        let fixture = try Fixture()
        fixture.chain.enqueueWrite(for: fixture.key, leaving: .position(700)) { /* Fehler verschluckt: nichts geschrieben */ }
        #expect(fixture.chain.unsavedResume(for: fixture.key) == .position(700))
        await fixture.chain.flush()
        #expect(fixture.chain.unsavedResume(for: fixture.key) == nil)
        #expect(try fixture.rows().isEmpty)
    }

    @Test("Einträge verschiedener Folgen und Quellen stören sich nicht")
    func entriesOfDifferentEpisodesAreIndependent() async throws {
        let fixture = try Fixture()
        let other = EpisodeKey(sessionItem(streamID: "ep-2", title: "Folge 2", kind: .series, sourceID: fixture.source.id))
        let gate = SessionTestSignal()
        fixture.chain.enqueue { await gate.wait() }
        fixture.first.record(Self.time(600))
        #expect(fixture.chain.unsavedResume(for: other) == nil)
        #expect(fixture.chain.revision(for: other) == 0)
        await gate.open()
        await fixture.chain.flush()
    }

    @Test("Zuordnung der Entscheidung: zu früh und zu spät heißen von vorn, dazwischen die Position")
    func decisionMapping() {
        #expect(ResumeDecision(positionSeconds: 5, durationSeconds: 2_700, finished: false) == .noResume)
        #expect(ResumeDecision(positionSeconds: 600, durationSeconds: 2_700, finished: false) == .position(600))
        #expect(ResumeDecision(positionSeconds: 2_650, durationSeconds: 2_700, finished: false) == .noResume)
        #expect(ResumeDecision(positionSeconds: 600, durationSeconds: 2_700, finished: true) == .noResume)
    }
}
