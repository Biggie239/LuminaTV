import Foundation
import SwiftData
import Testing
import IPTVModels
import IPTVSync
@testable import IPTVMetadata
@testable import IPTVPlayer_iOS

/// B-907 PR 5b (Grenzliste Zeilen 22 und 24): Die Quellen-Naht räumt die Zeitmarken entfernter Quellen, und die
/// Fabrik liefert im Testmodus nie den echten Dienst. Dazu: Freigabe nur bei bestätigter Voraussetzung.
@Suite(.serialized) @MainActor struct EpisodeSegmentSourceSyncHostedTests {

    #if DEBUG
    // MARK: Zeile 24 — Umgebung

    @Test func noLiveServiceUnderTests() throws {
        let bed = try WiringBed()
        defer { bed.tearDown() }
        let service = EpisodeSegmentServiceFactory.make(
            modelContainer: bed.container, clearance: bed.clearance,
            arguments: ["/app"], environment: ["XCTestConfigurationFilePath": "/tmp/x.xctestconfiguration"]
        )
        #expect(service == nil)
    }

    @Test(arguments: [["-UITestEpisodeSegments", "YES"], ["-UITestStoreFixture", "x"], ["-UITest"]])
    func aUITestArgumentDisablesTheLiveService(extra: [String]) throws {
        let bed = try WiringBed()
        defer { bed.tearDown() }
        let service = EpisodeSegmentServiceFactory.make(
            modelContainer: bed.container, clearance: bed.clearance,
            arguments: ["/app"] + extra, environment: [:]
        )
        #expect(service == nil)
    }

    @Test func aPlainLaunchBuildsTheLiveService() throws {
        let bed = try WiringBed()
        defer { bed.tearDown() }
        let service = EpisodeSegmentServiceFactory.make(
            modelContainer: bed.container, clearance: bed.clearance,
            arguments: ["/app", "-AppleLanguages", "(de)"], environment: [:]
        )
        #expect(service != nil)
    }
    #endif

    // MARK: Zeile 22 — Quellen-Naht

    private func seedRow(_ container: ModelContainer, source: UUID, stream: String) throws {
        let context = ModelContext(container)
        context.insert(CachedEpisodeSegments(sourceID: source, streamID: stream, imdbID: "tt0123456", season: 1, episode: 1))
        try context.save()
    }

    private func rows(_ container: ModelContainer) throws -> Set<UUID> {
        Set(try ModelContext(container).fetch(FetchDescriptor<CachedEpisodeSegments>()).map(\.sourceID))
    }

    @Test func theSeamPurgesRemovedSourcesAndKeepsLiveOnes() async throws {
        let bed = try WiringBed()
        defer { bed.tearDown() }
        let removed = UUID()
        try seedRow(bed.container, source: bed.source, stream: "a")
        try seedRow(bed.container, source: removed, stream: "b")

        let result = await EpisodeSegmentSourceSync.reconcile(
            service: bed.service, clearance: bed.clearance, readLiveSourceIDs: { [bed.source] }
        )
        #expect(result == .settled(purged: 1))
        #expect(try rows(bed.container) == [bed.source])
        #expect(bed.isOpen(bed.source) && !bed.isOpen(removed))
    }

    /// Nachtrag K1 (angepasst statt entfernt): Im Lesefenster ist eine Quelle, die **nicht mehr in der
    /// View-Liste** steht, schon zu — auch wenn die Datenbank sie noch kennt. Lebende Quellen bleiben offen (kein
    /// Schließen bei der Rückkehr aus Bild-in-Bild).
    @Test func aSourceMissingFromTheViewListIsClosedWhileTheListIsBeingRead() async throws {
        let bed = try WiringBed()
        defer { bed.tearDown() }
        let removed = UUID()
        bed.clearance.publishSources([bed.source, removed])
        let source = bed.source
        var seenDuringRead: (live: Bool, removed: Bool)?
        _ = await EpisodeSegmentSourceSync.reconcile(
            service: bed.service, clearance: bed.clearance, viewSourceIDs: [source],
            readLiveSourceIDs: {
                seenDuringRead = (bed.isOpen(source), bed.isOpen(removed))
                return [source, removed]
            }
        )
        #expect(seenDuringRead?.live == true, "die lebende Quelle bleibt im Lesefenster offen")
        #expect(seenDuringRead?.removed == false, "die aus der Oberfläche verschwundene Quelle ist vor dem Lesen zu")
        #expect(bed.isOpen(source) && bed.isOpen(removed), "bestätigt die Datenbank sie noch, öffnet die Veröffentlichung")
    }

    @Test func aFailedReadPurgesNothingAndClosesTheGate() async throws {
        let bed = try WiringBed()
        defer { bed.tearDown() }
        let other = UUID()
        try seedRow(bed.container, source: other, stream: "b")
        struct ReadFailure: Error {}

        let result = await EpisodeSegmentSourceSync.reconcile(
            service: bed.service, clearance: bed.clearance, readLiveSourceIDs: { throw ReadFailure() }
        )
        #expect(result == .readFailed)
        #expect(!result.isSettled)
        #expect(try rows(bed.container) == [other], "ein Lesefehler räumt nichts")
        #expect(!bed.isOpen(bed.source), "und schließt die Freigabe: der Bestand ist unbestätigt")
    }

    @Test func theSeamWithoutAServiceDoesNothing() async {
        let clearance = EpisodeSegmentClearance()
        let result = await EpisodeSegmentSourceSync.reconcile(
            service: nil, clearance: clearance, readLiveSourceIDs: { [UUID()] }
        )
        #expect(result == .skipped && result.isSettled)
        #expect(!clearance.isOpen(.local, sourceID: UUID()))
    }

    @Test func theLiveSourceReaderSeesStoredSources() throws {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let context = ModelContext(container)
        let source = Source(kind: .m3uURL, displayName: "Test", credentialRef: UUID())
        context.insert(source)
        try context.save()
        #expect(try EpisodeSegmentSourceSync.liveSourceIDs(in: container) == [source.id])
    }

    private struct ReadFailure: Error {}
}

/// Freigabe nur bei bestätigter Voraussetzung.
extension EpisodeSegmentSourceSyncHostedTests {
    //
    // Der echte Dienst mit Zähl-Transport hinter den Pegeln der App; „null Anfragen“ heißt `started == 0`.

    // MARK: Autoplay (Folgenwechsel derselben Sitzung)

    @Test func autoplayInTheForegroundSendsExactlyOneRequestForTheNextEpisode() async throws {
        let bed = try WiringBed()
        defer { bed.tearDown() }
        await bed.fetch(bed.request(stream: "ep-1"))
        #expect(bed.counter.started == 1)
        await bed.fetch(bed.request(stream: "ep-2"))
        #expect(bed.counter.started == 2, "genau eine Anfrage je Folge")
    }

    @Test func autoplayWhileInTheBackgroundSendsNothing() async throws {
        let bed = try WiringBed()
        defer { bed.tearDown() }
        await bed.fetch(bed.request(stream: "ep-1"))
        bed.clearance.enterBackground()
        await bed.fetch(bed.request(stream: "ep-2"))
        #expect(bed.counter.started == 1, "im Hintergrund geht für die nächste Folge nichts hinaus")
        #expect(try bed.rowCount() == 1)
    }

    // MARK: Wartender Abruf über Hintergrund und Rückkehr

    @Test func aResponseArrivingInTheBackgroundStoresNothing() async throws {
        let bed = try WiringBed()
        defer { bed.tearDown() }
        let gate = bed.counter.holdResponses()
        let task = Task { @MainActor in await bed.fetch(bed.request()) }
        #expect(await bed.waitForStarts(1))

        bed.clearance.enterBackground()
        await gate.open()
        await task.value
        #expect(try bed.rowCount() == 0, "die Antwort trifft im Hintergrund ein und wird verworfen")
        #expect(bed.counter.started == 1)
    }

    @Test func aReturnToTheForegroundBeforeTheResponseStoresIt() async throws {
        let bed = try WiringBed()
        defer { bed.tearDown() }
        let gate = bed.counter.holdResponses()
        let task = Task { @MainActor in await bed.fetch(bed.request()) }
        #expect(await bed.waitForStarts(1))

        bed.clearance.enterBackground()
        bed.clearance.enterForeground(confirmedSources: [bed.source])
        await gate.open()
        await task.value
        #expect(try bed.rowCount() == 1, "dokumentiert: Die Anfrage lief im Vordergrund, gesendet wurde nichts Neues")
        #expect(bed.counter.started == 1)
    }

    // MARK: Quellenfehler

    @Test func aFailedSourceReadClosesTheGateForNewRequests() async throws {
        let bed = try WiringBed()
        defer { bed.tearDown() }
        let result = await EpisodeSegmentSourceSync.reconcile(
            service: bed.service, clearance: bed.clearance, readLiveSourceIDs: { throw ReadFailure() }
        )
        #expect(result == .readFailed)
        await bed.fetch(bed.request())
        #expect(bed.counter.prepared == 0 && bed.counter.started == 0, "unbestätigter Bestand: keine Anfrage")
        #expect(try bed.rowCount() == 0)

        // Erholung ohne Änderung der Quellenliste: Der nächste erfolgreiche Lauf bestätigt die Liste.
        let healed = await EpisodeSegmentSourceSync.reconcile(
            service: bed.service, clearance: bed.clearance, readLiveSourceIDs: { [bed.source] }
        )
        #expect(healed == .settled(purged: 0))
        await bed.fetch(bed.request())
        #expect(bed.counter.started == 1)
    }

    @Test func aFailedSourceReadWhileARequestIsInFlightStoresNothing() async throws {
        let bed = try WiringBed()
        defer { bed.tearDown() }
        let gate = bed.counter.holdResponses()
        let task = Task { @MainActor in await bed.fetch(bed.request()) }
        #expect(await bed.waitForStarts(1))

        _ = await EpisodeSegmentSourceSync.reconcile(
            service: bed.service, clearance: bed.clearance, readLiveSourceIDs: { throw ReadFailure() }
        )
        await gate.open()
        await task.value
        #expect(try bed.rowCount() == 0, "die Antwort trifft auf einen unbestätigten Bestand")
    }

    @Test func anUnreadableInventoryIsRetriedWithoutAChangeOfTheSourceList() async throws {
        let bed = try WiringBed()
        defer { bed.tearDown() }
        let removed = UUID()
        try seedRow(bed.container, source: bed.source, stream: "a")
        try seedRow(bed.container, source: removed, stream: "b")
        bed.inventoryFails.value = true

        let first = await EpisodeSegmentSourceSync.reconcile(
            service: bed.service, clearance: bed.clearance, readLiveSourceIDs: { [bed.source] }
        )
        #expect(first == .purgeIncomplete(purged: 0) && !first.isSettled)
        #expect(try bed.rowCount() == 2, "nichts geräumt, nichts von der lebenden Quelle verloren")
        // Die entfernte Quelle ist bestätigt unbekannt: weder Anfrage noch Speicherung.
        await bed.fetch(EpisodeSegmentRequest(
            sourceID: removed, streamID: "c", reference: EpisodeSegmentReference(imdbID: "tt0123456", season: 1, episode: 1)
        ))
        #expect(bed.counter.started == 0)
        #expect(try bed.rowCount() == 2)

        bed.inventoryFails.value = false
        let second = await EpisodeSegmentSourceSync.reconcile(
            service: bed.service, clearance: bed.clearance, readLiveSourceIDs: { [bed.source] }
        )
        #expect(second == .settled(purged: 1))
        #expect(try bed.rowSources() == [bed.source], "die Zeile der lebenden Quelle bleibt erhalten")
    }

    @Test func aFailedDeleteIsRetriedWithoutAChangeOfTheSourceList() async throws {
        let bed = try WiringBed()
        defer { bed.tearDown() }
        let removed = UUID()
        try seedRow(bed.container, source: bed.source, stream: "a")
        try seedRow(bed.container, source: removed, stream: "b")

        // Ein laufender Reset weist das Löschen ab.
        let quiesce = ActivityQuiesce()
        let first = await ActivityQuiesce.$current.withValue(quiesce) { () async -> EpisodeSegmentSourceSyncResult in
            quiesce.engage()
            defer { quiesce.release() }
            return await EpisodeSegmentSourceSync.reconcile(
                service: bed.service, clearance: bed.clearance, readLiveSourceIDs: { [bed.source] }
            )
        }
        #expect(first == .purgeIncomplete(purged: 0))
        #expect(try bed.rowCount() == 2)

        let second = await EpisodeSegmentSourceSync.reconcile(
            service: bed.service, clearance: bed.clearance, readLiveSourceIDs: { [bed.source] }
        )
        #expect(second == .settled(purged: 1))
        #expect(try bed.rowSources() == [bed.source])
    }

    // MARK: Wiederanlauf (gedeckelt, abbrechbar)

    @Test func theRetryRunsUntilTheSyncSettlesAndThenStops() async throws {
        let bed = try WiringBed()
        defer { bed.tearDown() }
        var reads = 0
        var slept: [Duration] = []
        let result = await EpisodeSegmentSourceSync.reconcileWithRetry(
            service: bed.service, clearance: bed.clearance,
            delays: [.seconds(5), .seconds(30), .seconds(120)],
            sleep: { slept.append($0) },
            readLiveSourceIDs: {
                reads += 1
                if reads <= 2 { throw ReadFailure() }
                return [bed.source]
            }
        )
        #expect(result == .settled(purged: 0))
        #expect(slept == [.seconds(5), .seconds(30)], "zwei Fehlversuche, dann erledigt: kein weiterer Schlaf")
        #expect(reads == 3)
        #expect(bed.isOpen(bed.source))
    }

    @Test func theRetryIsCappedAndLeavesTheGateClosed() async throws {
        let bed = try WiringBed()
        defer { bed.tearDown() }
        var reads = 0
        let result = await EpisodeSegmentSourceSync.reconcileWithRetry(
            service: bed.service, clearance: bed.clearance,
            delays: [.seconds(5), .seconds(30), .seconds(120)], sleep: { _ in },
            readLiveSourceIDs: { reads += 1; throw ReadFailure() }
        )
        #expect(result == .readFailed)
        #expect(reads == 4, "ein erster Lauf plus drei Wiederholungen, danach ist Schluss")
        #expect(!bed.isOpen(bed.source))
    }

    @Test func aCancelledWaitEndsTheRetry() async throws {
        let bed = try WiringBed()
        defer { bed.tearDown() }
        var reads = 0
        let result = await EpisodeSegmentSourceSync.reconcileWithRetry(
            service: bed.service, clearance: bed.clearance,
            delays: [.seconds(5), .seconds(30)], sleep: { _ in throw CancellationError() },
            readLiveSourceIDs: { reads += 1; throw ReadFailure() }
        )
        #expect(result == .readFailed)
        #expect(reads == 1)
    }

    @Test func aSettledRunNeverSleeps() async throws {
        let bed = try WiringBed()
        defer { bed.tearDown() }
        var slept = 0
        let result = await EpisodeSegmentSourceSync.reconcileWithRetry(
            service: bed.service, clearance: bed.clearance, sleep: { _ in slept += 1 },
            readLiveSourceIDs: { [bed.source] }
        )
        #expect(result.isSettled)
        #expect(slept == 0)
    }
}

/// Der Auslöser (`EpisodeSegmentSourceSync.run`) ohne View, mit kontrollierbarem Schlaf.
/// Alphabet der Eingänge: L (Liste ändert sich), P (Phase), C1 (Abbruch im Warten), C2 (Abbruch nach der
/// Rückkehr aus dem Dienst), R (Ergebnis), T (Neuversuch nach 5, 30, 120 s).
extension EpisodeSegmentSourceSyncHostedTests {
    /// Zählt Schlafaufrufe und Lesevorgänge; der Schlaf wartet, bis die Aufgabe abgebrochen wird.
    @MainActor final class Probe {
        var reads = 0
        var slept: [Duration] = []
        var handle: Task<EpisodeSegmentSourceSyncResult?, Never>?

        func waitForSleeps(_ count: Int) async -> Bool {
            for _ in 0..<2_000 {
                if slept.count >= count { return true }
                try? await Task.sleep(for: .milliseconds(5))
            }
            return false
        }
    }

    /// Ein Lauf des Auslösers als eigene Aufgabe; `sleep` blockiert, bis die Aufgabe abgebrochen wird.
    private func startRun(
        _ bed: WiringBed, _ probe: Probe,
        read: @escaping @MainActor () throws -> Set<UUID>
    ) -> Task<EpisodeSegmentSourceSyncResult?, Never> {
        let task = Task { @MainActor in
            await EpisodeSegmentSourceSync.run(
                service: bed.service, clearance: bed.clearance,
                sleep: { delay in
                    probe.slept.append(delay)
                    try await Task.sleep(for: .seconds(3_600))
                },
                readLiveSourceIDs: { probe.reads += 1; return try read() }
            )
        }
        probe.handle = task
        return task
    }

    // MARK: L — A, dann A+T mit offenem Inventar, dann zurück zu A

    @Test func returningToTheEarlierListPurgesTheSourceThatWasAddedInBetween() async throws {
        let bed = try WiringBed()
        defer { bed.tearDown() }
        let added = UUID()
        let source = bed.source
        let probe = Probe()
        try seedRow(bed.container, source: source, stream: "a")
        try seedRow(bed.container, source: added, stream: "b")

        let first = await startRun(bed, probe, read: { [source] }).value
        #expect(first == .settled(purged: 1), "die Waise der Ausgangslage wird geräumt")
        try seedRow(bed.container, source: added, stream: "c")

        bed.inventoryFails.value = true
        let middle = startRun(bed, probe, read: { [source, added] })
        #expect(await probe.waitForSleeps(1), "das Inventar scheitert: Der Lauf wartet im Neuversuch")
        #expect(bed.isOpen(added))
        middle.cancel()
        _ = await middle.value

        bed.inventoryFails.value = false
        let back = await startRun(bed, probe, read: { [source] }).value
        #expect(back?.isSettled == true)
        #expect(!bed.isOpen(added), "die entfernte Quelle ist unbekannt")
        #expect(bed.isOpen(source))
        #expect(try bed.rowSources() == [source], "ihre Zeilen sind geräumt, die der lebenden Quelle bleiben")
        await bed.fetch(EpisodeSegmentRequest(
            sourceID: added, streamID: "x", reference: EpisodeSegmentReference(imdbID: "tt0123456", season: 1, episode: 1)
        ))
        #expect(bed.counter.started == 0, "für die entfernte Quelle geht nichts hinaus")
        #expect(try bed.rowSources() == [source], "und ein neuer Abruf legt keine Zeile an")
    }

    @Test func returningToTheEarlierListAfterAReadFailureReopensTheLiveSource() async throws {
        let bed = try WiringBed()
        defer { bed.tearDown() }
        let source = bed.source
        let probe = Probe()
        _ = await startRun(bed, probe, read: { [source] }).value
        #expect(bed.isOpen(source))

        let middle = startRun(bed, probe, read: { throw ReadFailure() })
        #expect(await probe.waitForSleeps(1), "das Lesen scheitert: Der Lauf wartet im Neuversuch")
        #expect(!bed.isOpen(source), "die Freigabe ist zu")
        middle.cancel()
        _ = await middle.value

        let back = await startRun(bed, probe, read: { [source] }).value
        #expect(back == .settled(purged: 0))
        #expect(bed.isOpen(source), "die lebende Quelle ist wieder freigegeben")
        await bed.fetch(bed.request())
        #expect(bed.counter.started == 1)
    }

    // MARK: C1 — Abbruch im Warten

    @Test func aCancelWhileWaitingSetsNothingAndTheNextTriggerReconcilesFully() async throws {
        let bed = try WiringBed()
        defer { bed.tearDown() }
        let source = bed.source
        let probe = Probe()

        let task = startRun(bed, probe, read: { throw ReadFailure() })
        #expect(await probe.waitForSleeps(1))
        task.cancel()
        #expect(await task.value == .readFailed, "kein weiterer Abgleich nach dem Abbruch")
        #expect(probe.reads == 1)
        #expect(!bed.isOpen(source), "der Abbruch setzt keine Freigabe")

        let next = await startRun(bed, probe, read: { [source] }).value
        #expect(next == .settled(purged: 0))
        #expect(probe.reads == 2 && bed.isOpen(source))
    }

    // MARK: C2 — Abbruch nach der Rückkehr aus dem Dienst

    @Test func aCancelAfterTheServiceReturnedSetsNothingAndSkipsTheRetry() async throws {
        let bed = try WiringBed()
        defer { bed.tearDown() }
        let source = bed.source
        let probe = Probe()
        bed.inventoryFails.value = true

        // Der Abbruch trifft den Lauf nach dem Lesen: Die Räumung im Dienst läuft noch, danach ist er überholt.
        let task = startRun(bed, probe, read: { probe.handle?.cancel(); return [source] })
        #expect(await task.value == .purgeIncomplete(purged: 0))
        #expect(probe.reads == 1 && probe.slept.isEmpty, "der überholte Lauf wartet und versucht nichts mehr")

        bed.inventoryFails.value = false
        let next = await startRun(bed, probe, read: { [source] }).value
        #expect(next == .settled(purged: 0), "der nächste Auslöser gleicht vollständig ab")
    }

    // MARK: P — Phase

    /// Der Auslöser läuft in jeder Phase: Nach einem gescheiterten Öffnen heilt der nächste Lauf ohne Listenwechsel.
    @Test func aLaterRunHealsAnOpenFailureWithoutAListChange() async throws {
        let bed = try WiringBed()
        defer { bed.tearDown() }
        let source = bed.source
        let probe = Probe()

        let failed = startRun(bed, probe, read: { throw ReadFailure() })
        #expect(await probe.waitForSleeps(1))
        failed.cancel()
        _ = await failed.value
        #expect(!bed.isOpen(source))

        // Dieselbe Liste, neuer Lauf (zum Beispiel nach dem Phasenwechsel oder dem Wiederanlauf-Zähler): heilt.
        let healed = await startRun(bed, probe, read: { [source] }).value
        #expect(healed == .settled(purged: 0))
        #expect(bed.isOpen(source))
    }

    // MARK: D3 — Schlaf kehrt nach dem Abbruch normal zurück

    @Test func aSleepThatReturnsAfterACancelStartsNoFurtherReconcile() async throws {
        let bed = try WiringBed()
        defer { bed.tearDown() }
        let probe = Probe()
        let task = Task { @MainActor in
            await EpisodeSegmentSourceSync.run(
                service: bed.service, clearance: bed.clearance,
                sleep: { delay in
                    probe.slept.append(delay)
                    // Der Abbruch trifft den Schlaf, der Schlaf kehrt trotzdem normal zurück (kein Wurf).
                    probe.handle?.cancel()
                },
                readLiveSourceIDs: { probe.reads += 1; throw ReadFailure() }
            )
        }
        probe.handle = task
        #expect(await task.value == .readFailed)
        #expect(probe.reads == 1, "nach dem Abbruch kein weiterer Abgleich")
        #expect(probe.slept == [.seconds(5)])
    }

    // MARK: D4 — Abbruch, während der Dienst räumt

    @Test func aCancelWhileTheServiceIsPurgingSetsNothingAndSkipsTheRetry() async throws {
        let bed = try WiringBed()
        defer { bed.tearDown() }
        let source = bed.source
        let probe = Probe()
        bed.inventoryFails.value = true
        let cancelled = WiringFlag(false)
        let handle = WiringTaskHandle()
        // Der Abbruch trifft den Lauf genau im Inventarzugriff des Dienstes (der Dienst räumt gerade).
        bed.inventoryHold.action = {
            handle.cancel()
            cancelled.value = true
        }

        let task = startRun(bed, probe, read: { [source] })
        handle.set(task)
        #expect(await task.value == .purgeIncomplete(purged: 0))
        #expect(cancelled.value, "der Abbruch kam im Dienst")
        #expect(probe.reads == 1 && probe.slept.isEmpty, "der abgebrochene Lauf wiederholt nichts")

        bed.inventoryHold.action = nil
        bed.inventoryFails.value = false
        let next = await startRun(bed, probe, read: { [source] }).value
        #expect(next == .settled(purged: 0), "der nächste Lauf erledigt es")
    }

    // MARK: R, T — Ergebnis und Neuversuch

    @Test func theRetryUsesFiveThirtyAndOneHundredTwentySecondsAndStops() async throws {
        let bed = try WiringBed()
        defer { bed.tearDown() }
        var slept: [Duration] = []
        let result = await EpisodeSegmentSourceSync.run(
            service: bed.service, clearance: bed.clearance,
            sleep: { slept.append($0) }, readLiveSourceIDs: { throw ReadFailure() }
        )
        #expect(result == .readFailed)
        #expect(slept == [.seconds(5), .seconds(30), .seconds(120)])
    }

    @Test func anIncompletePurgeIsRetriedByTheTriggerUntilItSettles() async throws {
        let bed = try WiringBed()
        defer { bed.tearDown() }
        let removed = UUID()
        let source = bed.source
        try seedRow(bed.container, source: source, stream: "a")
        try seedRow(bed.container, source: removed, stream: "b")
        bed.inventoryFails.value = true
        let inventory = bed.inventoryFails

        let result = await EpisodeSegmentSourceSync.run(
            service: bed.service, clearance: bed.clearance,
            sleep: { _ in inventory.value = false }, readLiveSourceIDs: { [source] }
        )
        #expect(result == .settled(purged: 1))
        #expect(try bed.rowSources() == [source])
    }
}
