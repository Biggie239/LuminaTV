import Foundation
import IPTVModels
import SwiftData
import Testing
@testable import IPTVMetadata

private let day: TimeInterval = 24 * 60 * 60

/// Eine Sperre, die **Abbrüche ignoriert** (Vorbild `ReleaseGate` in `CardArtworkLoaderDefaultLimitTests`):
/// So gewinnt in Tests ein erfolgreicher Abschluss gegen einen schon ausgelösten Abbruch.
private final class IntroDBCancelIgnoringGate: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<Void, Never>?
    private var isOpen = false
    private var arrivedFlag = false

    var arrived: Bool { lock.withLock { arrivedFlag } }

    func wait() async {
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            let resumeNow = lock.withLock { () -> Bool in
                arrivedFlag = true
                if isOpen { return true }
                self.continuation = continuation
                return false
            }
            if resumeNow { continuation.resume() }
        }
    }

    func open() {
        let pending = lock.withLock { () -> CheckedContinuation<Void, Never>? in
            isOpen = true
            defer { continuation = nil }
            return continuation
        }
        pending?.resume()
    }
}

private func ref(_ episode: Int) -> EpisodeSegmentReference {
    EpisodeSegmentReference(imdbID: "tt7777777", season: 1, episode: episode)!
}

/// Ablaufsicherung nach dem Plan-Nachtrag vom 2026-11-26: Jede Wirkung (Senden,
/// Speichern, Ausgeben) läuft durch eine Prüfstelle; Widerruf, Reset, Referenzwechsel, Schalter, Quelle und
/// Abbruch entwerten sie.
@Suite struct EpisodeSegmentTicketTests {
    // MARK: Senden

    @Test func aResetCompletedInTheLastMomentSendsAndBooksNothing() async throws {
        let bed = try EpisodeSegmentBed()
        let quiesce = ActivityQuiesce()
        bed.transport.beforeGate = {
            quiesce.engage()
            quiesce.release()
        }
        let shown = await ActivityQuiesce.$current.withValue(quiesce) { await bed.segments(bed.request()) }
        #expect(shown == nil)
        #expect(bed.transport.calls == 0)
        #expect(bed.dayCounter == nil)
    }

    @Test func aCancelInTheLastMomentSendsAndBooksNothing() async throws {
        let bed = try EpisodeSegmentBed()
        bed.transport.beforeGate = { withUnsafeCurrentTask { $0?.cancel() } }
        let shown = await Task { await bed.segments(bed.request()) }.value
        #expect(shown == nil)
        #expect(bed.transport.calls == 0)
        #expect(bed.dayCounter == nil)
    }

    @Test func aReturnToTheFirstReferenceDoesNotReviveTheOldOrder() async throws {
        let bed = try EpisodeSegmentBed { _ in IntroDBFixtures.ok(IntroDBFixtures.introOnly) }
        let latch = MDBListTestLatch()
        bed.transport.setLatch(latch)
        let blocker = Task { await bed.segments(bed.request("ep-2", reference: IntroDBTestRefs.c)) }
        await latch.waitForArrivals(1)

        let first = Task { await bed.segments(bed.request(reference: IntroDBTestRefs.a)) }
        #expect(await mdblistEventually { await bed.service.waitingCount == 1 })
        let other = Task { await bed.segments(bed.request(reference: IntroDBTestRefs.b)) }
        #expect(await mdblistEventually { await bed.service.waitingCount == 2 })
        let again = Task { await bed.segments(bed.request(reference: IntroDBTestRefs.a)) }
        #expect(await mdblistEventually { await bed.service.waitingCount == 3 })
        await latch.open()

        _ = await blocker.value
        #expect(await first.value == nil, "A→B→A: der erste A-Auftrag bleibt überholt")
        #expect(await other.value == nil)
        #expect(await again.value?.intro != nil)
        #expect(bed.transport.calls == 2)
    }

    // MARK: Speichern

    @Test func aRevokeAtTheCommitPointStoresNothingAndLeavesNoPendingChange() async throws {
        let bed = try EpisodeSegmentBed()
        // 1. Eingang, 2. Sendeabschnitt, 3. Commit der Antwort — dort fällt die Freigabe.
        let asked = IntroDBAskCounter()
        let permit = EpisodeSegmentFetchPermit { asked.next() < 2 }
        #expect(await bed.segments(bed.request(), permit: permit) == nil)
        #expect(bed.transport.calls == 1)
        #expect(try bed.rowCount() == 0)
        // Ein späteres Speichern übernimmt nichts Verworfenes.
        #expect(await bed.segments(bed.request("ep-2", reference: IntroDBTestRefs.c)) != nil)
        let rows = try bed.rows()
        #expect(rows.map(\.streamID) == ["ep-2"])
    }

    @Test func aRevokedOrDisabledStartDoesNotRebindTheRow() async throws {
        let bed = try EpisodeSegmentBed()
        try bed.seed(reference: IntroDBTestRefs.a)
        let revoked = EpisodeSegmentPermitSource()
        let permit = revoked.permit()
        revoked.revoke()
        #expect(await bed.segments(bed.request(reference: IntroDBTestRefs.b), permit: permit) == nil)
        #expect(try bed.rows().first?.reference == IntroDBTestRefs.a)

        bed.enabled.value = false
        #expect(await bed.segments(bed.request(reference: IntroDBTestRefs.b)) == nil)
        let row = try #require(try bed.rows().first)
        #expect(row.reference == IntroDBTestRefs.a)
        #expect(row.segments == IntroDBTestBed.seededSegments)
        #expect(bed.transport.calls == 0)
    }

    @Test func theSwitchTurnedOffDuringTheFetchStoresAndShowsNothing() async throws {
        let bed = try EpisodeSegmentBed()
        try bed.seed(age: 90 * day)
        let before = try #require(try bed.rows().first?.fetchedAt)
        let latch = MDBListTestLatch()
        bed.transport.setLatch(latch)
        let task = Task { await bed.segments(bed.request()) }
        await latch.waitForArrivals(1)
        bed.enabled.value = false
        await latch.open()
        #expect(await task.value == nil)
        #expect(try bed.rows().first?.fetchedAt == before)
    }

    @Test func theSwitchTurnedOffWhileWaitingForTheSlotShowsNoCachedMarks() async throws {
        let bed = try EpisodeSegmentBed()
        try bed.seed(age: 90 * day)
        let latch = MDBListTestLatch()
        bed.transport.setLatch(latch)
        let blocker = Task { await bed.segments(bed.request("ep-2", reference: IntroDBTestRefs.c)) }
        await latch.waitForArrivals(1)
        let waiting = Task { await bed.segments(bed.request()) }
        #expect(await mdblistEventually { await bed.service.waitingCount == 1 })
        bed.enabled.value = false
        await latch.open()
        _ = await blocker.value
        #expect(await waiting.value == nil)
    }

    @Test func purgeInvalidatesRunningOrdersOfThatSource() async throws {
        let bed = try EpisodeSegmentBed()
        let latch = MDBListTestLatch()
        bed.transport.setLatch(latch)
        let task = Task { await bed.segments(bed.request()) }
        await latch.waitForArrivals(1)
        #expect(await bed.service.purge(sourceID: bed.source))
        await latch.open()
        #expect(await task.value == nil, "die Quelle bleibt „bekannt“, die Bindung ist trotzdem entwertet")
        #expect(try bed.rowCount() == 0)
    }

    // MARK: Abbruch gegen Erfolg

    @Test func aSuccessThatLosesAgainstTheCancelDoesNotResetTheFailureSeries() async throws {
        let bed = try EpisodeSegmentBed { _ in throw URLError(.timedOut) }
        _ = await bed.segments(bed.request("f1", reference: ref(1)))
        _ = await bed.segments(bed.request("f2", reference: ref(2)))
        #expect(await bed.service.consecutiveFailures == 2)

        let gate = IntroDBCancelIgnoringGate()
        bed.transport.setReply { _ in
            await gate.wait()
            return IntroDBFixtures.ok(IntroDBFixtures.introOnly)
        }
        let task = Task { await bed.segments(bed.request("ok", reference: ref(3))) }
        #expect(await mdblistEventually { gate.arrived })
        task.cancel()
        gate.open()
        #expect(await task.value == nil)
        #expect(await bed.service.consecutiveFailures == 2, "der abgebrochene Erfolg bucht nichts")
        #expect(try bed.rows().allSatisfy { $0.streamID != "ok" })
    }

    @Test func aCancelledAnswerWith429BooksNoServerPause() async throws {
        let gate = IntroDBCancelIgnoringGate()
        let bed = try EpisodeSegmentBed { _ in
            await gate.wait()
            return IntroDBTransport.Response(statusCode: 429, data: Data(), retryAfter: 60)
        }
        let task = Task { await bed.segments(bed.request()) }
        #expect(await mdblistEventually { gate.arrived })
        task.cancel()
        gate.open()
        _ = await task.value
        #expect(bed.serverPause == nil)
    }

    @Test func anOvertakenAnswerStillBooksTheServerPause() async throws {
        let bed = try EpisodeSegmentBed { _ in IntroDBTransport.Response(statusCode: 429, data: Data(), retryAfter: 60) }
        let latch = MDBListTestLatch()
        bed.transport.setLatch(latch)
        let overtaken = Task { await bed.segments(bed.request(reference: IntroDBTestRefs.a)) }
        await latch.waitForArrivals(1)
        let newer = Task { await bed.segments(bed.request(reference: IntroDBTestRefs.b)) }
        #expect(await mdblistEventually { await bed.service.waitingCount == 1 })
        await latch.open()
        #expect(await overtaken.value == nil)
        _ = await newer.value
        #expect(bed.serverPause != nil, "Wissen über die Gegenstelle gilt auch für überholte Antworten")
    }

    // MARK: Ausgabe

    @Test func aRevokeAfterTheServiceReturnedYieldsNoMarks() async throws {
        let bed = try EpisodeSegmentBed()
        let source = EpisodeSegmentPermitSource()
        let delivery = await bed.service.segments(for: bed.request(), permit: source.permit())
        source.revoke()
        #expect(!delivery.apply { _ in Issue.record("Marken nach Widerruf") })

        let quiesce = ActivityQuiesce()
        let afterReset = await ActivityQuiesce.$current.withValue(quiesce) {
            await bed.service.segments(for: bed.request(), permit: bed.permits.permit())
        }
        quiesce.engage()
        quiesce.release()
        #expect(!afterReset.apply { _ in Issue.record("Marken nach Reset") })
    }

    @Test func storedNeedsAValidPermit() async throws {
        let bed = try EpisodeSegmentBed()
        try bed.seed()
        let source = EpisodeSegmentPermitSource()
        let permit = source.permit()
        source.revoke()
        #expect(await bed.stored(bed.request(), permit: permit) == nil)
        #expect(await bed.stored(bed.request()) == IntroDBTestBed.seededSegments)
    }

    // MARK: Struktur

    @Test func theServiceHasOneGuardSite() throws {
        let directory = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appending(path: "Sources/IPTVMetadata")
        let names = ["EpisodeSegmentService.swift", "EpisodeSegmentService+Access.swift", "EpisodeSegmentService+Gate.swift"]
        var guardSites = 0
        for name in names {
            let code = try String(contentsOf: directory.appending(path: name), encoding: .utf8)
                .split(separator: "\n", omittingEmptySubsequences: false)
                .filter { !$0.trimmingCharacters(in: .whitespaces).hasPrefix("//") }
                .joined(separator: "\n")
            guardSites += code.components(separatedBy: "performIfValid").count - 1
            #expect(!code.contains(".isValid"), "\(name) fragt die Freigabe außerhalb der Prüfstelle")
        }
        #expect(guardSites == 1, "genau eine Prüfstelle")
    }

    @Test(.timeLimit(.minutes(1)))
    func revokeFromTheMainActorDoesNotDeadlockWithCommits() async throws {
        let bed = try EpisodeSegmentBed()
        let source = EpisodeSegmentPermitSource()
        let revoker = Task { @MainActor in
            for _ in 0..<200 {
                source.revoke()
                await Task.yield()
            }
        }
        for index in 0..<20 {
            _ = await bed.segments(bed.request("d\(index)", reference: ref(index + 1)), permit: source.permit())
        }
        await revoker.value
        #expect(bed.transport.calls <= 20)
    }
}

/// Zählt, wie oft eine Freigabe gefragt wurde.
final class IntroDBAskCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0

    func next() -> Int {
        lock.withLock {
            defer { count += 1 }
            return count
        }
    }
}

/// Attrappe eines Netzauftrags: merkt `resume` und `cancel`, beendet sich nie von selbst.
private final class IntroDBFakeTask: IntroDBTransportTask, @unchecked Sendable {
    private let lock = NSLock()
    private var resumedFlag = false
    private var cancelledFlag = false
    var resumed: Bool { lock.withLock { resumedFlag } }
    var cancelled: Bool { lock.withLock { cancelledFlag } }
    func resume() { lock.withLock { resumedFlag = true } }
    func cancel() { lock.withLock { cancelledFlag = true } }
}

/// Platz bis zum echten Ende, einmalige Antwort, Wechsel trotz gescheitertem Save.
@Suite struct EpisodeSegmentRoundThreeTests {
    @Test func aCancelledRunningTaskReportsOnlyAfterTheSessionCompletesIt() async throws {
        let collector = IntroDBLiveCollector(limit: 1_024)
        let task = IntroDBFakeTask()
        collector.start(task)
        #expect(task.resumed)
        let finished = IntroDBTestFlag(false)
        let waiter = Task {
            defer { finished.value = true }
            return try await collector.result()
        }
        try await Task.sleep(for: .milliseconds(50))
        collector.cancel()
        #expect(task.cancelled)
        try await Task.sleep(for: .milliseconds(100))
        #expect(!finished.value, "erst das Ende des Auftrags gibt den Platz frei")
        collector.complete(error: URLError(.cancelled))
        await #expect(throws: (any Error).self) { try await waiter.value }
        #expect(finished.value)
    }

    @Test func aCancelBeforeStartReportsAtOnceAndNeverResumes() async throws {
        let collector = IntroDBLiveCollector(limit: 1_024)
        collector.cancel()
        let task = IntroDBFakeTask()
        collector.start(task)
        #expect(!task.resumed)
        await #expect(throws: CancellationError.self) { try await collector.result() }
    }

    @Test func aSecondResultCallFailsAtOnceAndTheFirstStillGetsTheAnswer() async throws {
        let collector = IntroDBLiveCollector(limit: 1_024)
        // Die erste Abholung registriert sich synchron; erst das Signal macht die zweite zur zweiten.
        let attached = IntroDBTestFlag(false)
        let firstDone = IntroDBTestFlag(false)
        let first = Task {
            defer { firstDone.value = true }
            return try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<IntroDBTransport.Response, Error>) in
                collector.attach(continuation)
                attached.value = true
            }
        }
        while !attached.value { await Task.yield() }
        // Die zweite Abholung muss sofort scheitern. Kehrt der Fehler zurück (sie würde warten), schließt der
        // Test den Auftrag trotzdem ab — beide Abholungen enden, kein Hänger.
        let secondDone = IntroDBTestFlag(false)
        let second = Task {
            defer { secondDone.value = true }
            return try await collector.result()
        }
        let deadline = ContinuousClock.now.advanced(by: .seconds(2))
        while !secondDone.value, ContinuousClock.now < deadline { await Task.yield() }
        #expect(secondDone.value, "die zweite Abholung hat gewartet statt sofort abzulehnen")
        let url = try #require(URL(string: "https://api.introdb.app/segments"))
        _ = collector.receive(response: try #require(HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)))
        collector.complete(error: nil)
        // Beide Rückläufe nur mit Frist abwarten: Ginge die erste Registrierung verloren, käme sie nie zurück.
        let firstDeadline = ContinuousClock.now.advanced(by: .seconds(2))
        while !firstDone.value, ContinuousClock.now < firstDeadline { await Task.yield() }
        #expect(firstDone.value, "die erste Abholung wurde von der zweiten verdrängt")
        if secondDone.value {
            await #expect(throws: IntroDBError.invalidRequest) { try await second.value }
        }
        if firstDone.value {
            #expect(try await first.value.statusCode == 200)
        }
    }

    @Test func aFailedSaveOnAReferenceChangeStillRetiresTheOldOrderAndRow() async throws {
        let bed = try EpisodeSegmentBed()
        try bed.seed(reference: IntroDBTestRefs.a, age: 90 * 24 * 60 * 60)
        let latch = MDBListTestLatch()
        bed.transport.setLatch(latch)
        let old = Task { await bed.segments(bed.request(reference: IntroDBTestRefs.a)) }
        await latch.waitForArrivals(1)

        // Wechsel zu B mit gescheitertem Save: Die Zeile trägt nach dem Rollback noch A.
        bed.saveFails.value = true
        #expect(await bed.segments(bed.request(reference: IntroDBTestRefs.b)) == nil)
        #expect(try bed.rows().first?.reference == IntroDBTestRefs.a)
        bed.saveFails.value = false

        await latch.open()
        #expect(await old.value == nil, "der alte Auftrag ist überholt und schreibt nicht")
        #expect(try bed.rows().first?.reference == IntroDBTestRefs.a)
        #expect(try bed.rows().first?.fetchedAt != bed.clock.now, "keine neue Antwort für A gespeichert")
        // Weder ohne Kontext noch mit A erscheinen die Marken der alten Zeile.
        #expect(await bed.stored(bed.request(reference: nil)) == nil)
        #expect(await bed.stored(bed.request(reference: IntroDBTestRefs.a)) == nil)
    }

    @Test func manyLaterStreamsDoNotRevealTheRowOfAFailedSwitch() async throws {
        let bed = try EpisodeSegmentBed()
        try bed.seed(reference: IntroDBTestRefs.a)
        bed.online.value = false
        bed.saveFails.value = true
        _ = await bed.segments(bed.request(reference: IntroDBTestRefs.b))
        bed.saveFails.value = false
        #expect(try bed.rows().first?.reference == IntroDBTestRefs.a)
        // Mehr Streams als die frühere Obergrenze der Merkliste (512): offline binden sie nur.
        for index in 0..<600 {
            _ = await bed.segments(bed.request("x\(index)", reference: IntroDBTestRefs.c))
        }
        #expect(await bed.stored(bed.request(reference: nil)) == nil, "die alte Zeile bleibt gesperrt")
        #expect(bed.transport.calls == 0)
    }

    @Test func aReturnAfterAFailedSwitchDoesNotReviveTheRetiredMarks() async throws {
        let bed = try EpisodeSegmentBed()
        try bed.seed(reference: IntroDBTestRefs.a)
        bed.online.value = false
        // A → B mit gescheitertem Save, dann zurück zu A — alles offline.
        bed.saveFails.value = true
        #expect(await bed.segments(bed.request(reference: IntroDBTestRefs.b)) == nil)
        bed.saveFails.value = false
        #expect(await bed.segments(bed.request(reference: IntroDBTestRefs.a)) == nil, "die frische Zeile A bleibt entwertet")
        #expect(await bed.stored(bed.request(reference: nil)) == nil)
        #expect(bed.transport.calls == 0)
        // Erst eine neue Antwort hebt die Entwertung auf.
        bed.online.value = true
        #expect(await bed.segments(bed.request(reference: IntroDBTestRefs.a)) != nil)
        #expect(bed.transport.calls == 1)
        #expect(await bed.stored(bed.request(reference: nil)) != nil)
    }

    @Test func aSuccessfulSwitchDoesNotLeaveTheRowRetired() async throws {
        let bed = try EpisodeSegmentBed()
        try bed.seed(reference: IntroDBTestRefs.a)
        bed.online.value = false
        _ = await bed.segments(bed.request(reference: IntroDBTestRefs.b))
        #expect(await bed.service.isRetired(bed.request(reference: IntroDBTestRefs.b)) == false)
        #expect(try bed.rows().first?.reference == IntroDBTestRefs.b)
    }

    @Test func aRefusedPurgeKeepsARetiredRowHidden() async throws {
        let bed = try EpisodeSegmentBed()
        try bed.seed(reference: IntroDBTestRefs.a)
        bed.online.value = false
        bed.saveFails.value = true
        _ = await bed.segments(bed.request(reference: IntroDBTestRefs.b))
        bed.saveFails.value = false
        let quiesce = ActivityQuiesce()
        let purged = await ActivityQuiesce.$current.withValue(quiesce) { () async -> Bool in
            quiesce.engage()
            defer { quiesce.release() }
            return await bed.service.purge(sourceID: bed.source)
        }
        #expect(!purged, "der Reset wies das Löschen ab")
        #expect(try bed.rows().first?.reference == IntroDBTestRefs.a)
        #expect(await bed.stored(bed.request(reference: nil)) == nil, "die alte Zeile bleibt gesperrt")
        #expect(await bed.segments(bed.request(reference: IntroDBTestRefs.a)) == nil)
    }
}
