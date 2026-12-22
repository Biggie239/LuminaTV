import Foundation
import SwiftData
import SwiftUI
import Testing
import IPTVModels
import IPTVSync
@testable import IPTVMetadata
@testable import IPTVPlayerSession
@testable import IPTVPlayer_iOS

/// B-907 PR 5b (Grenzliste Zeilen 3, 6, 9, 11, 19, 22, 24, 25 und G2): Der **echte** Dienst mit einem
/// Zähl-Transport hinter dem Freigabefenster der App. „Nichts geht hinaus“ heißt: weder `prepare` noch `start` des
/// Transports wurde je gerufen. Ein Gegentest belegt, dass der Aufbau überhaupt senden kann.
@Suite(.serialized) @MainActor struct EpisodeSegmentsWiringHostedTests {

    // MARK: Zeilen 3 und 9 — Start ohne Kontext

    @Test func pipReturnSendsNothing() async throws {
        let bed = try WiringBed()
        defer { bed.tearDown() }
        await bed.fetch(bed.request(withContext: false))
        #expect(bed.counter.prepared == 0 && bed.counter.started == 0)
    }

    @Test func aDownloadStartWithoutContextSendsNothing() async throws {
        let bed = try WiringBed()
        defer { bed.tearDown() }
        await bed.fetch(bed.request(stream: "download-1", withContext: false))
        await bed.fetch(bed.request(stream: "download-2", withContext: false))
        #expect(bed.counter.prepared == 0 && bed.counter.started == 0)
    }

    /// Gegentest: Mit Kontext, online, im Vordergrund, Schalter an und bekannter Quelle geht genau eine Anfrage hinaus.
    @Test func aStartWithContextSendsExactlyOnce() async throws {
        let bed = try WiringBed()
        defer { bed.tearDown() }
        await bed.fetch(bed.request())
        #expect(bed.counter.started == 1)
    }

    @Test func aPiPReturnDropsTheContextOnTheWayToThePlayer() {
        let context = SeriesSegmentContext()
        context.imdbID = "tt0123456"
        #expect(SeriesSegmentContextRule.carried(context, isRestoringFromPiP: true) == nil)
    }

    // MARK: Zeile 6 und 19 — Pegel

    @Test func backgroundClosesTheNetworkWindow() throws {
        let bed = try WiringBed()
        defer { bed.tearDown() }
        #expect(bed.isOpen(bed.source, .network))
        bed.clearance.enterBackground()
        #expect(!bed.isOpen(bed.source, .network))
        bed.clearance.enterForeground(confirmedSources: [bed.source])
        #expect(bed.isOpen(bed.source, .network))
    }

    /// B1 (umgebaut auf das Fenster): Ohne gemeldeten Netzstand geht nichts hinaus.
    @Test func anUnknownPathCountsAsOffline() {
        let clearance = EpisodeSegmentClearance()
        let source = UUID()
        clearance.enterForeground(confirmedSources: [source])
        #expect(!clearance.isOpen(.network, sourceID: source), "ohne gemeldeten Netzstand geht nichts hinaus")
        clearance.noteOnline(false)
        #expect(!clearance.isOpen(.network, sourceID: source))
    }

    @Test func backgroundSendsNothingAndForegroundSendsAgain() async throws {
        let bed = try WiringBed()
        defer { bed.tearDown() }
        bed.clearance.enterBackground()
        await bed.fetch(bed.request())
        #expect(bed.counter.prepared == 0 && bed.counter.started == 0)
        bed.clearance.enterForeground(confirmedSources: [bed.source])
        await bed.fetch(bed.request())
        #expect(bed.counter.started == 1)
    }

    @Test func offlineSendsNothing() async throws {
        let bed = try WiringBed()
        defer { bed.tearDown() }
        bed.clearance.noteOnline(false)
        await bed.fetch(bed.request())
        #expect(bed.counter.prepared == 0 && bed.counter.started == 0)
    }

    /// G2: Der Pfad-Monitor spiegelt seinen Netzstand ohne fälligen Refresh in das Fenster — gleich bei der Bindung
    /// und mit jeder weiteren Pfadmeldung. Der Test erzeugt einen nicht gestarteten Monitor und meldet von Hand.
    @Test func theNetworkMonitorMirrorsTheOnlineStateWithoutARefresh() {
        let monitor = NetworkClassMonitor(startsMonitor: false)
        let clearance = EpisodeSegmentClearance()
        let source = UUID()
        clearance.enterForeground(confirmedSources: [source])
        monitor.mirrorOnlineState(into: clearance)
        #expect(!clearance.isOpen(.network, sourceID: source), "vor der ersten Pfadmeldung: unbekannt = offline")
        monitor.receivedOnlineState(true)
        #expect(clearance.isOpen(.network, sourceID: source), "nach der ersten Pfadmeldung: online")
        monitor.receivedOnlineState(false)
        #expect(!clearance.isOpen(.network, sourceID: source))
    }

    /// K5: Eine überholte ältere Pfadmeldung (spätes „online“ nach einem jüngeren „offline“) ändert nichts.
    @Test func anOvertakenPathReportKeepsTheWindowOffline() async throws {
        let bed = try WiringBed()
        defer { bed.tearDown() }
        let monitor = NetworkClassMonitor(startsMonitor: false)
        monitor.mirrorOnlineState(into: bed.clearance)
        monitor.receivedOnlineState(true, sequence: 1)
        monitor.receivedOnlineState(false, sequence: 3)
        monitor.receivedOnlineState(true, sequence: 2)
        #expect(!bed.isOpen(bed.source, .network), "das spätere „online“ der Nummer 2 ist überholt")
        await bed.fetch(bed.request())
        #expect(bed.counter.prepared == 0 && bed.counter.started == 0, "offline: 0 Starts")
        monitor.receivedOnlineState(true, sequence: 4)
        #expect(bed.isOpen(bed.source, .network), "eine jüngere Meldung gilt")
    }

    // MARK: Zeile 11 — Schalter

    @Test func theSwitchOffSendsNothing() async throws {
        let bed = try WiringBed()
        defer { bed.tearDown() }
        bed.enabled.value = false
        await bed.fetch(bed.request())
        #expect(bed.counter.prepared == 0 && bed.counter.started == 0)
    }

    @Test func theSwitchOffAttachesNoAccess() throws {
        let bed = try WiringBed()
        defer { bed.tearDown() }
        bed.defaults.set(false, forKey: SkipOfferSetting.key)
        #expect(EpisodeSegmentAccessAttachment.access(
            service: bed.service, defaults: bed.defaults, context: SeriesSegmentContext(), override: nil
        ) == nil)
    }

    @Test func theSwitchOnWithAServiceAttachesAnAccessThatReadsTheContextLate() throws {
        let bed = try WiringBed()
        defer { bed.tearDown() }
        let context = SeriesSegmentContext()
        let access = try #require(EpisodeSegmentAccessAttachment.access(
            service: bed.service, defaults: bed.defaults, context: context, override: nil
        ))
        #expect(access.seriesIMDbID() == nil)
        context.imdbID = "tt0123456"
        #expect(access.seriesIMDbID() == "tt0123456", "R2: die Nummer wird beim Start gelesen, nicht beim Anhängen")
    }

    @Test func noServiceAttachesNoAccess() throws {
        let bed = try WiringBed()
        defer { bed.tearDown() }
        #expect(EpisodeSegmentAccessAttachment.access(
            service: nil, defaults: bed.defaults, context: nil, override: nil
        ) == nil)
    }

    // MARK: Zeile 25 — DEBUG-Testanbieter

    #if DEBUG
    @Test func theUITestProviderWinsOverTheLiveService() throws {
        let bed = try WiringBed()
        defer { bed.tearDown() }
        let made = UITestEpisodeSegments.access(
            arguments: ["/app", "-UITestEpisodeSegments", "YES"], durationSource: { 1800 }
        )
        let override = try #require(made)
        let attached = EpisodeSegmentAccessAttachment.access(
            service: bed.service, defaults: bed.defaults, context: nil, override: override
        )
        let chosen = try #require(attached)
        #expect(chosen.provider is UITestEpisodeSegments.Provider)
        // Auch bei ausgeschaltetem Schalter bleibt der Testanbieter (nur mit Startargument, ohne Netz).
        bed.defaults.set(false, forKey: SkipOfferSetting.key)
        #expect(EpisodeSegmentAccessAttachment.access(
            service: bed.service, defaults: bed.defaults, context: nil, override: override
        ) != nil)
    }

    #endif
}

// MARK: - Das Freigabefenster im Wechsel der Phase, der Quellenliste und beim Löschen (Neuaufbau)

/// Jeder Test hat einen Kontrollfall (die lebende Quelle sendet und speichert) und prüft den Zwischenstand
/// **vor** der Räumung: Die Räumung wird zurückgehalten, die offene Antwort vollständig verarbeitet, die Zeile vor
/// der Räumung geprüft.
extension EpisodeSegmentsWiringHostedTests {
    private func removedRequest(_ source: UUID, stream: String = "u") -> EpisodeSegmentRequest {
        EpisodeSegmentRequest(
            sourceID: source, streamID: stream,
            reference: EpisodeSegmentReference(imdbID: "tt0123456", season: 1, episode: 1)
        )
    }

    private func seedRow(_ container: ModelContainer, source: UUID, stream: String) throws {
        let context = ModelContext(container)
        context.insert(CachedEpisodeSegments(sourceID: source, streamID: stream, imdbID: "tt0123456", season: 1, episode: 1))
        try context.save()
    }

    // MARK: A1 und K2 — `.inactive` und die Rückkehr

    /// A1: `.active` ↔ `.inactive` (Systemdialog) lässt das Fenster offen und liest nichts neu.
    @Test func inactiveKeepsTheWindowOpenWithoutReadingAgain() throws {
        let bed = try WiringBed()
        defer { bed.tearDown() }
        var reads = 0
        for phase in [ScenePhase.inactive, .active, .inactive] {
            let outcome = EpisodeSegmentSourceSync.phaseChanged(
                to: phase, clearance: bed.clearance, readLiveSourceIDs: { reads += 1; return [] }
            )
            #expect(outcome == .unchanged)
        }
        #expect(reads == 0, "das Fenster ist schon offen: keine erneute Lesung")
        #expect(bed.isOpen(bed.source, .network), "und die bestätigte Liste bleibt unverändert")
    }

    @Test func theBackgroundClosesAndTheReturnReadsTheSourcesInOneStep() throws {
        let bed = try WiringBed()
        defer { bed.tearDown() }
        let source = bed.source
        #expect(EpisodeSegmentSourceSync.phaseChanged(
            to: .background, clearance: bed.clearance, readLiveSourceIDs: { [source] }
        ) == .closed)
        #expect(!bed.isOpen(source, .network))
        #expect(bed.isOpen(source), "lokal bleibt die Quelle bestätigt")
        #expect(EpisodeSegmentSourceSync.phaseChanged(
            to: .active, clearance: bed.clearance, readLiveSourceIDs: { [source] }
        ) == .reopened)
        #expect(bed.isOpen(source, .network))
    }

    /// A8: Rückkehr vor der Antwort, die Quelle lebt — über den Phasenwechsel der App.
    @Test func aReturnThroughThePhaseHandlerBeforeTheResponseStoresIt() async throws {
        let bed = try WiringBed()
        defer { bed.tearDown() }
        let source = bed.source
        let gate = bed.counter.holdResponses()
        let task = Task { @MainActor in await bed.fetch(bed.request()) }
        #expect(await bed.waitForStarts(1))

        _ = EpisodeSegmentSourceSync.phaseChanged(to: .background, clearance: bed.clearance, readLiveSourceIDs: { [source] })
        _ = EpisodeSegmentSourceSync.phaseChanged(to: .active, clearance: bed.clearance, readLiveSourceIDs: { [source] })
        await gate.open()
        await task.value
        #expect(try bed.rowCount() == 1, "Nutzerentscheid: Die Quelle lebt, die Antwort wird gespeichert")
        #expect(bed.counter.started == 1)
    }

    // MARK: A9 — Quelle im Hintergrund entfernt, Abgleich verzögert

    @Test(arguments: [ScenePhase.inactive, ScenePhase.active])
    func aSourceRemovedInTheBackgroundIsClosedBeforeTheWindowReopens(phase: ScenePhase) async throws {
        let bed = try WiringBed()
        defer { bed.tearDown() }
        let live = bed.source
        let removed = UUID()
        bed.clearance.publishSources([live, removed])
        try seedRow(bed.container, source: removed, stream: "old")
        let gate = bed.counter.holdResponses()
        // Höchstens ein Abruf ist gleichzeitig unterwegs: Die Anfrage der Quelle, die entfernt wird, läuft.
        let removedTask = Task { @MainActor in await bed.fetch(removedRequest(removed)) }
        #expect(await bed.waitForStarts(1), "die Anfrage läuft, solange das Fenster für die Quelle offen war")

        _ = EpisodeSegmentSourceSync.phaseChanged(to: .background, clearance: bed.clearance, readLiveSourceIDs: { [live] })
        // Die Quelle ist im Hintergrund entfernt worden; die Rückkehr liest sie synchron, der Abgleich folgt später.
        _ = EpisodeSegmentSourceSync.phaseChanged(to: phase, clearance: bed.clearance, readLiveSourceIDs: { [live] })
        await gate.open()
        await removedTask.value
        await bed.fetch(bed.request())

        // Zwischenstand VOR der Räumung (sie ist noch nicht gelaufen).
        let before = try ModelContext(bed.container).fetch(FetchDescriptor<CachedEpisodeSegments>())
        #expect(before.filter { $0.sourceID == removed }.map(\.streamID) == ["old"], "keine neue Zeile für die entfernte Quelle")
        #expect(before.contains { $0.sourceID == live }, "die lebende Quelle speichert (Kontrollfall)")

        let result = await EpisodeSegmentSourceSync.reconcile(
            service: bed.service, clearance: bed.clearance, viewSourceIDs: [live], readLiveSourceIDs: { [live] }
        )
        #expect(result == .settled(purged: 1))
        #expect(try bed.rowSources() == [live], "nach dem Abgleich sind die Zeilen der entfernten Quelle weg")
    }

    // MARK: A10 und K2 — gescheitertes Öffnen

    @Test func aFailedReadWhileReopeningKeepsEverySourceClosedUntilTheSeamConfirms() async throws {
        let bed = try WiringBed()
        defer { bed.tearDown() }
        let source = bed.source
        struct ReadFailure: Error {}
        // Ein abgeschlossener Vorlauf: die Naht hat die Liste bestätigt.
        let first = await EpisodeSegmentSourceSync.run(
            service: bed.service, clearance: bed.clearance, readLiveSourceIDs: { [source] }
        )
        #expect(first == .settled(purged: 0))

        // `.background → .inactive` mit unveränderter Liste, Lesen scheitert.
        _ = EpisodeSegmentSourceSync.phaseChanged(to: .background, clearance: bed.clearance, readLiveSourceIDs: { [source] })
        let outcome = EpisodeSegmentSourceSync.phaseChanged(
            to: .inactive, clearance: bed.clearance, readLiveSourceIDs: { throw ReadFailure() }
        )
        #expect(outcome == .readFailed, "daran hängt der Wiederanlauf der Naht (Zähler im Trigger)")
        #expect(!bed.clearance.isInBackground, "das Fenster ist offen …")
        #expect(!bed.isOpen(source), "… aber jede Quelle ist zu")
        await bed.fetch(bed.request())
        #expect(bed.counter.prepared == 0 && bed.counter.started == 0)

        // Der Wiederanlauf mit unveränderter Liste heilt.
        let healed = await EpisodeSegmentSourceSync.run(
            service: bed.service, clearance: bed.clearance, readLiveSourceIDs: { [source] }
        )
        #expect(healed == .settled(purged: 0))
        await bed.fetch(bed.request())
        #expect(bed.counter.started == 1)
    }

    // MARK: A11 — Erststart, neuer Container

    @Test func aNewServiceStartsWithUnconfirmedSources() throws {
        let bed = try WiringBed()
        defer { bed.tearDown() }
        #expect(bed.isOpen(bed.source))
        let service = EpisodeSegmentServiceFactory.make(
            modelContainer: bed.container, clearance: bed.clearance, arguments: ["/app"], environment: [:]
        )
        #expect(service != nil)
        #expect(!bed.isOpen(bed.source), "ein neuer Dienst beginnt unbestätigt, auch im Netzfenster")
        #expect(!bed.isOpen(bed.source, .network))
    }

    #if DEBUG
    @Test func theTestModeAlsoStartsUnconfirmed() throws {
        let bed = try WiringBed()
        defer { bed.tearDown() }
        let service = EpisodeSegmentServiceFactory.make(
            modelContainer: bed.container, clearance: bed.clearance,
            arguments: ["/app"], environment: ["XCTestConfigurationFilePath": "/tmp/x"]
        )
        #expect(service == nil)
        #expect(!bed.isOpen(bed.source))
    }
    #endif

    // MARK: C1 — Quelle entfernt, Antwort offen, Räumung noch nicht gelaufen

    @Test func anOpenResponseForARemovedSourceStoresNothing() async throws {
        let bed = try WiringBed()
        defer { bed.tearDown() }
        let live = bed.source
        let removed = UUID()
        bed.clearance.publishSources([live, removed])
        try seedRow(bed.container, source: removed, stream: "old")
        let gate = bed.counter.holdResponses()
        let removedTask = Task { @MainActor in await bed.fetch(removedRequest(removed)) }
        #expect(await bed.waitForStarts(1))

        // Die Naht veröffentlicht die Liste ohne die Quelle; die Räumung (`purgeRemovedSources`) ist zurückgehalten.
        bed.clearance.publishSources([live])
        #expect(!bed.isOpen(removed), "sofort zu ab Veröffentlichung")
        await gate.open()
        await removedTask.value
        await bed.fetch(bed.request())
        let rows = try ModelContext(bed.container).fetch(FetchDescriptor<CachedEpisodeSegments>())
        #expect(rows.filter { $0.sourceID == removed }.map(\.streamID) == ["old"], "keine neue Zeile vor der Räumung")
        #expect(rows.contains { $0.sourceID == live }, "Kontrollfall: Die lebende Quelle speichert")

        _ = await bed.service.purgeRemovedSources(known: [live])
        #expect(try bed.rowSources() == [live], "danach ist geräumt")
    }

    // MARK: C2 — Listenwechsel außerhalb von `.active`

    @Test(arguments: [ScenePhase.inactive, ScenePhase.background])
    func aListChangeOutsideActiveReconcilesLocally(phase: ScenePhase) async throws {
        let bed = try WiringBed()
        defer { bed.tearDown() }
        let live = bed.source
        let removed = UUID()
        bed.clearance.publishSources([live, removed])
        try seedRow(bed.container, source: live, stream: "a")
        try seedRow(bed.container, source: removed, stream: "b")
        _ = EpisodeSegmentSourceSync.phaseChanged(to: phase, clearance: bed.clearance, readLiveSourceIDs: { [live] })

        let result = await EpisodeSegmentSourceSync.run(
            service: bed.service, clearance: bed.clearance, viewSourceIDs: [live], readLiveSourceIDs: { [live] }
        )
        #expect(result == .settled(purged: 1), "die Naht läuft in jeder Phase und räumt lokal")
        #expect(try bed.rowSources() == [live])
        #expect(!bed.isOpen(removed))
        #expect(bed.counter.prepared == 0 && bed.counter.started == 0, "und sendet nichts")
    }
}

// MARK: - K1 — der lokale Löschweg

extension EpisodeSegmentsWiringHostedTests {
    /// Der Rückruf läuft im Repository, **bevor** gelöscht wird. Er prüft dort synchron (ein festgehaltener Abschnitt
    /// würde im Test den Hauptthread blockieren): zu, auch gegen eine gleichzeitige Veröffentlichung, und kein
    /// Wirkungsabschnitt beginnt mehr.
    @Test func aLocalDeletionClosesTheSourceBeforeTheDeleteCommit() async throws {
        let bed = try WiringBed()
        defer { bed.tearDown() }
        let real = EpisodeSegmentSourceSync.deletionObserver(clearance: bed.clearance, container: bed.container)
        let (clearance, container) = (bed.clearance, bed.container)
        let closedAtWillDelete = WiringFlag(false)
        let closedAfterPublication = WiringFlag(false)
        let noSectionBegan = WiringFlag(false)
        let sourceStillStored = WiringFlag(false)
        let observer = SourceDeletionObserver { event in
            real.notify(event)
            guard case .willDelete(let id) = event else { return }
            closedAtWillDelete.value = !clearance.isOpen(.local, sourceID: id)
            // Eine gleichzeitige Lesung vor dem Lösch-Commit bestätigt die Quelle noch: sie bleibt trotzdem zu.
            clearance.publishSources([id])
            closedAfterPublication.value = !clearance.isOpen(.local, sourceID: id)
            var ran = false
            noSectionBegan.value = !clearance.perform(.network, sourceID: id) { ran = true } && !ran
            sourceStillStored.value = ((try? ModelContext(container).fetchCount(FetchDescriptor<Source>())) ?? 0) == 1
        }
        let (id, funnel) = try await bed.seededSourceAndFunnel(observer: observer)
        await bed.fetch(bed.request())
        #expect(bed.counter.started == 1, "Kontrollfall: Eine lebende Quelle sendet")

        #expect(await funnel.delete(sourceID: id, credentialHint: nil) == .removed)
        #expect(closedAtWillDelete.value && closedAfterPublication.value && noSectionBegan.value && sourceStillStored.value)
        #expect(try await SourceRepository.make(modelContainer: bed.container).count() == 0)

        await bed.fetch(removedRequest(id))
        let bookings = await bed.service.dayCount()
        #expect(bed.counter.started == 1 && bookings == 1)
        #expect(try bed.rowSources() == [bed.source] && !bed.isOpen(id))
    }

    @Test func aFailedLocalDeletionConfirmsTheSourceAgainFromTheStore() async throws {
        let bed = try WiringBed()
        defer { bed.tearDown() }
        let observer = EpisodeSegmentSourceSync.deletionObserver(clearance: bed.clearance, container: bed.container)
        let (id, funnel) = try await bed.seededSourceAndFunnel(observer: observer)

        #expect(await bed.failingDelete(funnel: funnel, sourceID: id) == .failed)
        #expect(try await SourceRepository.make(modelContainer: bed.container).count() == 1, "die Quelle besteht")
        #expect(await bed.eventually { bed.isOpen(id) }, "aus dem tatsächlichen Bestand neu bestätigt: wieder offen")
    }

    /// Weg 1 (`reconcile`): Altstand vor lokalem Löschen wird nach `.didEnd` verworfen.
    @Test func aStaleReconcileReadCannotReopenALocallyDeletedSource() async throws {
        let bed = try WiringBed()
        defer { bed.tearDown() }
        let observer = EpisodeSegmentSourceSync.deletionObserver(clearance: bed.clearance, container: bed.container)
        let (doomed, _) = try await bed.seededSourceAndFunnel(observer: observer)
        let (openResponse, gate) = await bed.startHeldRequest(for: doomed)
        let (container, returned) = (bed.container, WiringFlag(false))
        let result = await EpisodeSegmentSourceSync.reconcile(service: bed.service, clearance: bed.clearance) {
            try WiringBed.readThenDeleteThroughDidEnd(container: container, doomed: doomed, observer: observer, returned: returned)
        }
        #expect(returned.value && result == .readFailed, "echter Altstand (kein Lesefehler) wird verworfen")
        #expect(try await bed.verifyStaleReadKeepsDeletedClosed(doomed: doomed, openResponse: openResponse, gate: gate))
    }

    /// Weg 2 (`phaseChanged`): Rückkehr aus dem Hintergrund mit Altstand hält Quellen gesperrt.
    @Test(arguments: [ScenePhase.inactive, ScenePhase.active])
    func aStaleForegroundReadCannotReopenALocallyDeletedSource(phase: ScenePhase) async throws {
        let bed = try WiringBed()
        defer { bed.tearDown() }
        let observer = EpisodeSegmentSourceSync.deletionObserver(clearance: bed.clearance, container: bed.container)
        let (doomed, _) = try await bed.seededSourceAndFunnel(observer: observer)
        let (openResponse, gate) = await bed.startHeldRequest(for: doomed)
        _ = EpisodeSegmentSourceSync.phaseChanged(to: .background, clearance: bed.clearance, readLiveSourceIDs: { [] })
        let (container, returned) = (bed.container, WiringFlag(false))
        let outcome = EpisodeSegmentSourceSync.phaseChanged(to: phase, clearance: bed.clearance) {
            try WiringBed.readThenDeleteThroughDidEnd(container: container, doomed: doomed, observer: observer, returned: returned)
        }
        #expect(returned.value && outcome == .readFailed && !bed.clearance.isInBackground && !bed.isOpen(bed.source))
        #expect(try await bed.verifyStaleReadKeepsDeletedClosed(doomed: doomed, openResponse: openResponse, gate: gate))
    }

    /// Weg 3 (Rückruf nach gescheiterter Löschung): Paralleles Löschen einer anderen Quelle überholt den
    /// Lesestand → Altstand verworfen, Wiederanlauf angestoßen, gelöschte Quelle bleibt zu.
    @Test func aStaleRecoveryReadAfterFailedDeletionCannotReopenAnotherDeletedSource() async throws {
        let bed = try WiringBed()
        defer { bed.tearDown() }
        let (retry, container) = (EpisodeSegmentSyncRetry(), bed.container)
        let repo = SourceRepository.make(modelContainer: container)
        let kept = try await repo.add(kind: .m3uURL, displayName: "Bleibt", credentialRef: nil)
        let doomed = try await repo.add(kind: .m3uURL, displayName: "Gelöscht", credentialRef: nil)
        bed.clearance.publishSources([bed.source, kept, doomed])
        let obs = EpisodeSegmentSourceSync.deletionObserver(clearance: bed.clearance, container: container)
        let returned = WiringFlag(false)
        let failingFunnel = await bed.detachedFunnel(observer: EpisodeSegmentSourceSync.deletionObserver(
            clearance: bed.clearance, container: container,
            readLiveSourceIDs: { try WiringBed.readThenDeleteThroughDidEnd(container: container, doomed: doomed, observer: obs, returned: returned) },
            onNeedsRetry: { retry.trigger() }
        ))
        let (openResponse, gate) = await bed.startHeldRequest(for: doomed)
        #expect(await bed.failingDelete(funnel: failingFunnel, sourceID: kept) == .failed)
        #expect(await bed.eventually { retry.count == 1 } && returned.value, "Altstand verworfen → Wiederanlauf")
        #expect(try await bed.verifyStaleReadKeepsDeletedClosed(doomed: doomed, openResponse: openResponse, gate: gate))
        let healed = await bed.runSeam()
        #expect(healed == .settled(purged: 1), "räumt die Bindung der gelöschten Quelle")
        #expect(bed.isOpen(kept) && !bed.isOpen(doomed))
    }

    /// Lesefehler nach gescheiterter Löschung stößt den gemeinsamen Wiederanlauf an und heilt ohne
    /// Änderung von Phase oder Quellenliste.
    @Test func aFailedRecoveryReadAfterFailedDeletionTriggersRetryAndReopensWithoutListChange() async throws {
        let bed = try WiringBed()
        defer { bed.tearDown() }
        struct ReadFailure: Error {}
        let (retry, container) = (EpisodeSegmentSyncRetry(), bed.container)
        let observer = EpisodeSegmentSourceSync.deletionObserver(
            clearance: bed.clearance, container: container,
            readLiveSourceIDs: { throw ReadFailure() }, onNeedsRetry: { retry.trigger() }
        )
        let (id, funnel) = try await bed.seededSourceAndFunnel(observer: observer)
        #expect(await bed.runSeam() == .settled(purged: 0))
        #expect(await bed.failingDelete(funnel: funnel, sourceID: id) == .failed)
        #expect(await bed.eventually { retry.count == 1 } && !bed.isOpen(id))
        let failedOnce = WiringFlag(false)
        let healed = await EpisodeSegmentSourceSync.run(
            service: bed.service, clearance: bed.clearance, delays: [.milliseconds(1)], sleep: { _ in },
            readLiveSourceIDs: {
                if !failedOnce.value { failedOnce.value = true; throw ReadFailure() }
                return try EpisodeSegmentSourceSync.liveSourceIDs(in: container)
            }
        )
        #expect(healed == .settled(purged: 0) && bed.isOpen(id))
    }
}

// MARK: - D — überlappende Abgleiche

/// Der **alte** Lauf steckt im Dienst: Seine Veröffentlichung ist geschehen, seine Räumung läuft. Genau dann — im
/// Inventarzugriff des Dienstes (`inventoryHold.action`, nicht blockierend: ein gehaltener Abschnitt im Dienst
/// blockierte hier den Hauptthread des Tests) — veröffentlicht der **neue** Lauf seine Liste. Lesen und
/// Veröffentlichen sind ein synchroner Schritt; deshalb steht die Veröffentlichung hier für den ganzen Schritt.
extension EpisodeSegmentsWiringHostedTests {
    /// D1: Ein alter Lauf steckt im Dienst, ein neuer veröffentlicht die Liste ohne T.
    @Test func anOlderRunStillInsideTheServiceCannotKeepARemovedSourceOpen() async throws {
        let bed = try WiringBed()
        defer { bed.tearDown() }
        let live = bed.source
        let removed = UUID()
        try seedRow(bed.container, source: removed, stream: "old")
        let clearance = bed.clearance
        let removedClosedInside = WiringFlag(false)
        let liveOpenInside = WiringFlag(false)
        let wasOpenBefore = WiringFlag(false)

        // Der alte Lauf hat [live, T] veröffentlicht und räumt jetzt.
        clearance.publishSources([live, removed])
        wasOpenBefore.value = clearance.isOpen(.local, sourceID: removed)
        bed.inventoryHold.action = {
            clearance.publishSources([live])
            removedClosedInside.value = !clearance.isOpen(.local, sourceID: removed)
            liveOpenInside.value = clearance.isOpen(.local, sourceID: live)
        }
        _ = await bed.service.purgeRemovedSources(known: [live, removed])
        bed.inventoryHold.action = nil

        #expect(wasOpenBefore.value, "der alte Lauf hatte T veröffentlicht")
        #expect(removedClosedInside.value, "T ist sofort zu, obwohl der alte Lauf noch im Dienst steckte")
        #expect(liveOpenInside.value)
        #expect(!bed.isOpen(removed), "Endstand vom neuen Lauf: Der alte setzt nach seiner Rückkehr nichts mehr")
        #expect(bed.isOpen(live))
        #expect(try bed.rowSources().contains(removed), "der alte Lauf kannte T noch: Zeilen stehen vorläufig")
        let newer = await EpisodeSegmentSourceSync.run(
            service: bed.service, clearance: bed.clearance, readLiveSourceIDs: { [live] }
        )
        let after = try bed.rowSources()
        #expect(newer == .settled(purged: 1) && !after.contains(removed))
    }

    /// D2: Der alte Lauf kennt die wieder hinzugefügte Quelle U nicht. Benannte Grenze: Er kann deren Cache räumen,
    /// ihre Freigabe aber nie zurücknehmen; der nächste Start ruft ab.
    @Test func anOlderRunMayDropTheCacheOfAReaddedSourceButNeverItsClearance() async throws {
        let bed = try WiringBed()
        defer { bed.tearDown() }
        let live = bed.source
        let readded = UUID()
        try seedRow(bed.container, source: readded, stream: "cache")
        let clearance = bed.clearance
        let openInside = WiringFlag(false)

        clearance.publishSources([live])
        bed.inventoryHold.action = {
            clearance.publishSources([live, readded])
            openInside.value = clearance.isOpen(.local, sourceID: readded)
        }
        _ = await bed.service.purgeRemovedSources(known: [live])
        bed.inventoryHold.action = nil

        #expect(openInside.value, "der neue Lauf öffnete U, während der alte noch im Dienst steckte")
        #expect(bed.isOpen(readded), "die Freigabe bleibt")
        #expect(try !bed.rowSources().contains(readded), "beobachtet: Der Cache der Quelle kann fehlen")
        await bed.fetch(removedRequest(readded))
        #expect(bed.counter.started == 1, "der nächste Start ruft wieder ab")
    }
}
