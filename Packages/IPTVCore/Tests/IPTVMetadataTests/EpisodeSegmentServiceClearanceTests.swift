import Foundation
import IPTVModels
import IPTVSync
import Testing
@testable import IPTVMetadata

/// B-907 PR 5b, Neuaufbau: Der Dienst wirkt **nur unter dem Freigabefenster**. Alle Tests hier
/// fahren das **echte** Fenster (`EpisodeSegmentClearance`). Den Wechsel „nach der Vorprüfung, vor dem Fenster“
/// setzt eine Freigabe, deren Gültigkeitsprüfung beim n-ten Durchlauf den Schließer ausführt
/// (`IntroDBClosingPermit`); jeder dieser Tests hat einen Kontrollfall ohne Schließer und belegt, dass der
/// Auslöser gefeuert hat. Überlapp wird mit festgehaltenen Abschnitten (`IntroDBHeldSection`) bewiesen.
@Suite struct EpisodeSegmentServiceClearanceTests {
    /// Alle Wege, auf denen eine Voraussetzung zwischen Vorprüfung und Wirkung wegfällt.
    enum Closer: CaseIterable, CustomTestStringConvertible, Sendable {
        case background, offline, sourceRemoved, listUnconfirmed, switchOff

        var testDescription: String {
            switch self {
            case .background: "Hintergrund"
            case .offline: "offline"
            case .sourceRemoved: "Quelle entfernt"
            case .listUnconfirmed: "Liste unbestätigt"
            case .switchOff: "Schalter aus"
            }
        }

        func close(_ bed: EpisodeSegmentBed) {
            guard let clearance = bed.clearance else { return }
            switch self {
            case .background: clearance.enterBackground()
            case .offline: clearance.noteOnline(false)
            case .sourceRemoved: clearance.publishSources([])
            case .listUnconfirmed: clearance.publishSources(nil)
            case .switchOff: bed.enabled.value = false
            }
        }

        func reopen(_ bed: EpisodeSegmentBed) {
            guard let clearance = bed.clearance else { return }
            switch self {
            case .background: clearance.enterForeground(confirmedSources: [bed.source])
            case .offline: clearance.noteOnline(true)
            case .sourceRemoved, .listUnconfirmed: clearance.publishSources([bed.source])
            case .switchOff: bed.enabled.value = true
            }
        }

        /// Bleibt das Lesen aus dem Speicher (`.local`) nach dem Schließen erlaubt?
        var keepsLocalReading: Bool {
            switch self {
            case .background, .offline: true
            case .sourceRemoved, .listUnconfirmed, .switchOff: false
            }
        }
    }

    /// Bleibt `flag` über eine kurze Schonfrist falsch? Nur ein Gegenbeweis (nie Voraussetzung für Grün); der
    /// Beweis selbst ist die Reihenfolge der Ereignisse nach dem Freigeben.
    private func staysFalse(_ flag: IntroDBTestFlag) async -> Bool {
        for _ in 0..<50 {
            if flag.value { return false }
            try? await Task.sleep(for: .milliseconds(2))
        }
        return true
    }

    // MARK: A3 — Schließer nach der Vorprüfung, vor dem Transportstart

    @Test(arguments: Closer.allCases)
    func closingAfterThePrecheckStartsNoTransportAndBooksNothing(closer: Closer) async throws {
        let bed = try EpisodeSegmentBed(realClearance: true)
        let closing = IntroDBClosingPermit(closeAt: 2) { [bed] in closer.close(bed) }

        #expect(await bed.segments(bed.request(), permit: closing.permit) == nil)
        #expect(closing.fired, "der Schließer feuerte nach der Sendevorprüfung, vor dem Fenster")
        #expect(bed.transport.calls == 0, "kein Transportstart")
        #expect(await bed.service.dayCount() == 0, "keine Buchung")
        #expect(try bed.rowCount() == 0)

        // Danach wieder offen: genau ein Start.
        closer.reopen(bed)
        #expect(await bed.segments(bed.request()) != nil)
        #expect(bed.transport.calls == 1)
        #expect(await bed.service.dayCount() == 1)
    }

    @Test func withoutACloserOneRequestStartsAndOneRowIsStored() async throws {
        let bed = try EpisodeSegmentBed(realClearance: true)
        let control = IntroDBClosingPermit(closeAt: nil) {}

        #expect(await bed.segments(bed.request(), permit: control.permit) != nil)
        #expect(!control.fired)
        #expect(bed.transport.calls == 1)
        #expect(await bed.service.dayCount() == 1)
        #expect(try bed.rowCount() == 1)
    }

    // MARK: A4 — Schließer während der Transportstart läuft

    @Test func closingTheWindowWaitsForARunningTransportStart() async throws {
        let bed = try EpisodeSegmentBed(realClearance: true)
        let clearance = try #require(bed.clearance)
        let held = IntroDBHeldSection()
        bed.transport.onStart = { held.enter() }
        let task = Task { await bed.segments(bed.request()) }
        #expect(await held.waitUntilArrived(), "der Transportstart läuft und hält das Fenster")

        let closed = IntroDBTestFlag(false)
        DispatchQueue.global().async {
            clearance.enterBackground()
            closed.value = true
        }
        #expect(await staysFalse(closed), "der Schließer wartet auf den laufenden Start")
        held.release()
        _ = await task.value
        #expect(await mdblistEventually { closed.value })
        #expect(bed.transport.calls == 1, "genau ein Start")

        _ = await bed.segments(bed.request("ep-2"))
        #expect(bed.transport.calls == 1, "danach keiner mehr")
    }

    // MARK: A6 — Schließer zwischen Vorbereitung und Commit der Antwort

    @Test(arguments: Closer.allCases)
    func aCloserBetweenPreparationAndCommitOfTheResponseStoresNothing(closer: Closer) async throws {
        let bed = try EpisodeSegmentBed(realClearance: true)
        let closing = IntroDBClosingPermit(closeAt: 3) { [bed] in closer.close(bed) }

        #expect(await bed.segments(bed.request(), permit: closing.permit) == nil, "keine frische Ausgabe")
        #expect(closing.fired)
        #expect(bed.transport.calls == 1, "die Antwort erreichte die Schreibstelle")
        #expect(try bed.rowCount() == 0, "und die vorbereitete Zeile wurde zurückgerollt")
    }

    @Test(arguments: Closer.allCases)
    func aCloserBetweenPreparationAndCommitOfTheResponseKeepsTheStoredRow(closer: Closer) async throws {
        let bed = try EpisodeSegmentBed(realClearance: true)
        try bed.seed(reference: IntroDBTestRefs.a, age: 40 * 24 * 3_600)
        let before = try bed.rows().map(\.fetchedAt)
        let closing = IntroDBClosingPermit(closeAt: 3) { [bed] in closer.close(bed) }

        let shown = await bed.segments(bed.request(), permit: closing.permit)
        #expect(closing.fired)
        #expect(bed.transport.calls == 1)
        #expect(shown == (closer.keepsLocalReading ? IntroDBTestBed.seededSegments : nil),
                "nur das Lesen aus dem Speicher bleibt — und nur, solange Quelle und Schalter gelten")
        #expect(try bed.rows().map(\.fetchedAt) == before, "die Zeile bleibt unverändert")
    }

    @Test func withoutACloserTheResponseReplacesTheStoredRow() async throws {
        let bed = try EpisodeSegmentBed(realClearance: true)
        try bed.seed(reference: IntroDBTestRefs.a, age: 40 * 24 * 3_600)
        let before = try bed.rows().map(\.fetchedAt)
        let control = IntroDBClosingPermit(closeAt: nil) {}

        #expect(await bed.segments(bed.request(), permit: control.permit) != IntroDBTestBed.seededSegments, "die frische Antwort ersetzt die alte")
        #expect(try bed.rows().map(\.fetchedAt) != before)
    }

    // MARK: A7 — Schließer während des Save

    @Test func closingTheWindowWaitsForARunningSave() async throws {
        let bed = try EpisodeSegmentBed(realClearance: true)
        let clearance = try #require(bed.clearance)
        let held = IntroDBHeldSection()
        bed.beforeSaveHook.set { held.enter() }
        let task = Task { await bed.segments(bed.request()) }
        #expect(await held.waitUntilArrived(), "die Antwort wird gerade gespeichert")

        let closed = IntroDBTestFlag(false)
        DispatchQueue.global().async {
            clearance.enterBackground()
            closed.value = true
        }
        #expect(await staysFalse(closed), "der Schließer wartet auf den laufenden Save")
        held.release()
        #expect(await task.value != nil)
        #expect(await mdblistEventually { closed.value })
        #expect(try bed.rowCount() == 1, "der Save lief vollständig vor dem Schließer")
    }

    // MARK: A8 — Rückkehr vor der Antwort, Quelle lebt

    @Test func aReturnBeforeTheResponseWithALivingSourceStoresIt() async throws {
        let bed = try EpisodeSegmentBed(realClearance: true)
        let clearance = try #require(bed.clearance)
        let latch = MDBListTestLatch()
        bed.transport.setLatch(latch)
        let task = Task { await bed.segments(bed.request()) }
        await latch.waitForArrivals(1)

        clearance.enterBackground()
        clearance.enterForeground(confirmedSources: [bed.source])
        await latch.open()

        #expect(await task.value != nil, "Nutzerentscheid: Die Antwort darf gespeichert werden, die Quelle lebt")
        #expect(try bed.rowCount() == 1)
        #expect(bed.transport.calls == 1)
    }

    @Test func aReturnBeforeTheResponseWithARemovedSourceStoresNothing() async throws {
        let bed = try EpisodeSegmentBed(realClearance: true)
        let clearance = try #require(bed.clearance)
        let latch = MDBListTestLatch()
        bed.transport.setLatch(latch)
        let task = Task { await bed.segments(bed.request()) }
        await latch.waitForArrivals(1)

        clearance.enterBackground()
        clearance.enterForeground(confirmedSources: [])
        await latch.open()

        #expect(await task.value == nil)
        #expect(try bed.rowCount() == 0)
    }

    // MARK: F2 — Widerruf und Schließer gleichzeitig bei gehaltenem Commit

    @Test func revokeAndClosingBothReturnAfterAHeldCommit() async throws {
        let bed = try EpisodeSegmentBed(realClearance: true)
        let clearance = try #require(bed.clearance)
        let held = IntroDBHeldSection()
        bed.transport.onStart = { held.enter() }
        let permits = bed.permits
        let task = Task { await bed.segments(bed.request(), permit: permits.permit()) }
        #expect(await held.waitUntilArrived())

        let revoked = IntroDBTestFlag(false)
        let closed = IntroDBTestFlag(false)
        DispatchQueue.global().async {
            permits.revoke()
            revoked.value = true
        }
        DispatchQueue.global().async {
            clearance.enterBackground()
            closed.value = true
        }
        held.release()
        #expect(await mdblistEventually { revoked.value && closed.value }, "beide kehren zurück, keine Verklemmung")
        _ = await task.value
        #expect(bed.transport.calls == 1)
    }

    // MARK: K5 — Reset und neue Instanz

    @Test func anOpenWindowThenAResetStoresNothingAndANewClearanceStartsUnconfirmed() async throws {
        let bed = try EpisodeSegmentBed(realClearance: true)
        let quiesce = ActivityQuiesce()
        let latch = MDBListTestLatch()
        bed.transport.setLatch(latch)
        let task = ActivityQuiesce.$current.withValue(quiesce) { Task { await bed.segments(bed.request()) } }
        await latch.waitForArrivals(1)

        quiesce.engage()
        quiesce.release()
        await latch.open()

        #expect(await task.value == nil, "die alte Antwort trägt nach dem Reset nichts mehr ein")
        #expect(try bed.rowCount() == 0)
        let fresh = EpisodeSegmentClearance()
        #expect(!fresh.isOpen(.local, sourceID: bed.source), "ein neuer Bootstrap beginnt mit unbestätigten Quellen")
    }
}
