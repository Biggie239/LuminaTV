import Foundation
import Testing
import IPTVModels
@testable import IPTVSync

/// B-905 PR 9, Plan §26.5 (G-4, G-5, G-8 bis G-10, G-19, G-21) und §26.14 (AO9-3, AO9-4, AO9-11): das Ende des Trägers, Reset,
/// Löschen, Abbrechen, Abgleich, Containerwechsel und die nachgereichte Hintergrundmeldung.
@Suite(.timeLimit(.minutes(3))) struct EPGCoordinatorCarriageEndTests {
    private static let updated = EPGRunResult.updated(count: 2, truncated: false)

    // MARK: - G-4, G-5: Ende des Trägers

    @Test func theCarrierEndingInBackgroundEndsCarriedRunsWithoutAWord() async throws {
        let harness = try await CarriageHarness()
        let run = harness.carriedSync(harness.first)
        #expect(await coordinatorAwaitRunning(harness.coordinator, harness.first))
        let id = try #require(await harness.attach())
        harness.carrier.appPhaseChanged(isBackground: true)
        #expect(await harness.waitForNotify(.uncarriedRuns))

        harness.carrier.systemDidExpire(id: id)

        #expect(await run.value == nil)
        #expect(await harness.coordinator.status().isEmpty, "kein Wort, das Brett ist leer")
        #expect(await harness.idle())
        #expect(await coordinatorWaitUntil { harness.log.events.contains("complete:\(id):false") })
    }

    @Test func carrierEndingInForegroundEndsNothing() async throws {
        let harness = try await CarriageHarness()
        let run = harness.carriedSync(harness.first)
        #expect(await coordinatorAwaitRunning(harness.coordinator, harness.first))
        let id = try #require(await harness.attach())

        harness.carrier.systemDidExpire(id: id)

        #expect(await harness.coordinator.queueSnapshot().running == harness.first, "der Lauf geht ungetragen weiter")
        #expect(harness.log.events.contains("complete:\(id):false"))
        harness.pair.latch.openUp()
        #expect(await run.value == Self.updated)
    }

    @Test func backgroundAfterAForegroundExpiryEndsAll() async throws {
        let harness = try await CarriageHarness()
        let run = harness.carriedSync(harness.first)
        #expect(await coordinatorAwaitRunning(harness.coordinator, harness.first))
        let id = try #require(await harness.attach())
        harness.carrier.systemDidExpire(id: id)

        harness.carrier.appPhaseChanged(isBackground: true)

        #expect(await run.value == nil, "ohne Träger endet auch ein einst getragener Lauf")
        #expect(await harness.idle())
    }

    // MARK: - G-8: Reset

    @Test func aResetDuringACarriedBackgroundRunDiscardsTheResult() async throws {
        let harness = try await CarriageHarness()
        let gate = ActivityQuiesce()
        let (carrier, coordinator, first) = (harness.carrier, harness.coordinator, harness.first)
        let run = Task {
            await ActivityQuiesce.$current.withValue(gate) {
                await carrier.carry {
                    await coordinator.syncNow(first, since: coordinator.admissionEpoch(carried: true), carried: true)
                } ?? nil
            }
        }
        #expect(await coordinatorAwaitRunning(coordinator, first))
        let id = try #require(await harness.attach())
        carrier.appPhaseChanged(isBackground: true)
        #expect(await harness.waitForNotify(.uncarriedRuns))

        gate.engage()
        gate.release()
        harness.pair.latch.openUp()

        #expect(await run.value == nil, "das Ergebnis eines überholten Laufs wird verworfen")
        #expect(await coordinator.status()[first] == nil)
        #expect(await coordinatorWaitUntil { harness.log.events.contains("complete:\(id):true") }, "der Auftrag wird abgeschlossen")
    }

    // MARK: - G-9: Löschen

    @Test func deletingTheSourceDuringACarriedRunEndsSuperseded() async throws {
        let harness = try await CarriageHarness()
        let run = harness.carriedSync(harness.first)
        #expect(await coordinatorAwaitRunning(harness.coordinator, harness.first))
        await harness.attach()
        harness.carrier.appPhaseChanged(isBackground: true)
        #expect(await harness.waitForNotify(.uncarriedRuns))

        try await harness.pair.world.device.repository.delete(entryID: harness.pair.first)
        harness.pair.latch.openUp()

        #expect(await run.value == .superseded, "die Auftragsprüfung an der Schreibstelle greift auch unter dem Träger")
    }

    // MARK: - G-10: Abbrechen

    @Test func cancellingACarriedSyncReleasesTheLease() async throws {
        let harness = try await CarriageHarness()
        let run = harness.carriedSync(harness.first)
        #expect(await coordinatorAwaitRunning(harness.coordinator, harness.first))
        let id = try #require(await harness.attach())

        await harness.coordinator.cancel(harness.first)

        #expect(await run.value == nil)
        #expect(await coordinatorWaitUntil { harness.carrier.snapshot().leases == 0 })
        #expect(await coordinatorWaitUntil { harness.log.events.contains("complete:\(id):true") })
    }

    // MARK: - G-19, AO9-3: Abgleich

    @Test func aReconcileStartedByACarriedRunEndsWithTheLastLease() async throws {
        let stepGate = CoordinatorLatch()
        let steps = ReconcileStepRecorder()
        steps.onStep = { _ in await stepGate.waitIgnoringCancellation() }
        let harness = try await CarriageHarness(beforeReconcileStep: steps.hook)
        let run = harness.carriedSync(harness.first)
        #expect(await coordinatorAwaitRunning(harness.coordinator, harness.first))
        let id = try #require(await harness.attach())
        // Der letzte Schein gehört dem Test: Erst wenn er fällt, endet im Hintergrund alles. Ohne ihn endete der Schein des
        // Laufs im selben Atemzug wie dessen Umschwenk, und der Abbruch überholte unter Last den ersten Schritt des
        // Abgleichs (Aktor-Warteschlange nach Priorität): Der Haken lief nie, der Test wartete ins Leere.
        guard let lastLease = await harness.holdAdmittedLease() else {
            // Früher Fehlerpfad: den schon gestarteten Lauf freigeben und sein Ende abwarten, damit nichts den Test überlebt.
            Issue.record("der Schein des Tests zählt, bevor der Lauf endet")
            harness.pair.latch.openUp()
            stepGate.openUp()
            _ = await run.value
            return
        }
        #expect(harness.carrier.snapshot().leases == 2, "Lauf und Test tragen je einen Schein")
        harness.carrier.appPhaseChanged(isBackground: true)
        #expect(await harness.waitForNotify(.uncarriedRuns))
        harness.pair.latch.openUp()
        #expect(await run.value == Self.updated)
        // Der gelungene Umschwenk fordert den Abgleich an; er hängt am Haken, der Schein des Tests hält noch.
        #expect(await coordinatorWaitUntil { steps.steps.isEmpty == false })

        // Unmittelbar vor der Freigabe: Der Schein des Tests ist der letzte, und noch hat nichts im Hintergrund alles beendet.
        // `raise` läuft synchron beim Ende des letzten Scheins, `notify` erst danach asynchron: Geprüft wird das frühere.
        #expect(harness.carrier.snapshot().leases == 1, "nur der Schein des Tests hält noch")
        #expect(!harness.log.events.contains("raise:\(EPGBackgroundEnd.allRuns.logName)"), "das Ende aller Läufe ist noch nicht ausgelöst")
        #expect(await harness.coordinator.reconcileIsCancelledForTest == false, "der Abgleich läuft noch")
        lastLease.release.openUp()
        await lastLease.task.value
        #expect(await harness.waitForNotify(.allRuns), "mit dem letzten Schein endet im Hintergrund alles — auch der Abgleich")
        #expect(await harness.coordinator.reconcileIsCancelledForTest == true, "der Abgleich ist abgebrochen")
        #expect(await coordinatorWaitUntil { harness.log.events.contains("complete:\(id):true") })
        stepGate.openUp()
        #expect(await reconcileSettles(harness.coordinator), "der Abgleich ist beendet, nicht eingefroren")
    }

    @Test func aReconcileCutByTheCarrierEndIsRepeatable() async throws {
        let stepGate = CoordinatorLatch()
        let steps = ReconcileStepRecorder()
        steps.onStep = { _ in await stepGate.waitIgnoringCancellation() }
        let harness = try await CarriageHarness(beforeReconcileStep: steps.hook)
        let run = harness.carriedSync(harness.first)
        #expect(await coordinatorAwaitRunning(harness.coordinator, harness.first))
        await harness.attach()
        harness.carrier.appPhaseChanged(isBackground: true)
        #expect(await harness.waitForNotify(.uncarriedRuns))
        harness.pair.latch.openUp()
        _ = await run.value
        #expect(await harness.waitForNotify(.allRuns))
        stepGate.openUp()
        #expect(await reconcileSettles(harness.coordinator))
        let runsBefore = await harness.coordinator.reconcileRunCount

        // Der Vordergrund fordert den Abgleich neu an: Er läuft wieder.
        harness.carrier.appPhaseChanged(isBackground: false)
        #expect(await reconcile(harness.coordinator))

        #expect(await harness.coordinator.reconcileRunCount == runsBefore + 1, "der abgeschnittene Abgleich ist wiederholbar")
    }

    // MARK: - G-21: Containerwechsel

    @Test func releasingTheContainerDuringACarriedRunEndsIt() async throws {
        let world = try CoordinatorWorld()
        let entry = try await world.addExternal()
        let latch = CoordinatorLatch()
        let carrier = EPGSyncCarrier(isOffered: { true })
        let log = CarriageLog()
        carrier.install(.recording(log))
        var dependencies = world.dependencies(download: world.download(latch: latch))
        dependencies.carrier = carrier
        let coordinator = EPGRefreshCoordinator.shared(container: world.container, dependencies: dependencies)
        defer { EPGRefreshCoordinator.release(container: world.container) }
        let target = EPGRefreshTarget.external(entryID: entry)
        let run = Task {
            await carrier.carry {
                await coordinator.syncNow(target, since: coordinator.admissionEpoch(carried: true), carried: true)
            } ?? nil
        }
        #expect(await coordinatorAwaitRunning(coordinator, target))
        #expect(await log.waitFor(prefix: "submit:"))
        #expect(carrier.systemDidStart(id: log.firstSubmittedID ?? ""))

        EPGRefreshCoordinator.release(container: world.container)

        #expect(await run.value == nil, "ein ersetzter Koordinator beendet auch getragene Läufe")
        #expect(coordinator.isRetired)
        #expect(await coordinatorWaitUntil { carrier.snapshot().leases == 0 })
    }

    // MARK: - AO9-4, AO9-11: nachgereichte Meldung

    @Test func aLateCarriedWishAfterTheExpiryIsRefusedAtOnce() async throws {
        let notifyGate = CoordinatorLatch()
        let harness = try await CarriageHarness(notifyGate: notifyGate)
        let run = harness.carriedSync(harness.first)
        #expect(await coordinatorAwaitRunning(harness.coordinator, harness.first))
        let id = try #require(await harness.attach())
        harness.carrier.appPhaseChanged(isBackground: true)
        let stale = harness.coordinator.admissionEpoch(carried: true)

        harness.carrier.systemDidExpire(id: id)

        // Der Abbruch hängt noch (die Meldung ist nachgereicht), die Epochen stehen aber schon.
        #expect(harness.coordinator.admissionEpoch(carried: true) == stale + 1, "synchron im Handler angehoben")
        let late = await harness.coordinator.syncNow(harness.second, since: stale, carried: true)
        #expect(late == nil, "ein Wunsch von vor dem Ablauf wird nicht mehr zugelassen")
        #expect(harness.recorder.downloads.filter { $0.host == CoordinatorPair.secondHost }.isEmpty)
        notifyGate.openUp()
        #expect(await run.value == nil)
    }

    @Test func aLateBackgroundReportNeverEndsAFreshRun() async throws {
        let notifyGate = CoordinatorLatch()
        let harness = try await CarriageHarness(notifyGate: notifyGate)
        let old = harness.carriedSync(harness.first)
        #expect(await coordinatorAwaitRunning(harness.coordinator, harness.first))
        let id = try #require(await harness.attach())
        harness.carrier.appPhaseChanged(isBackground: true)
        harness.carrier.systemDidExpire(id: id)
        // Der Nutzer tippt in Apples Anzeige: Die App öffnet sich, und ein frischer Abruf beginnt.
        harness.carrier.appPhaseChanged(isBackground: false)
        let fresh = harness.carriedSync(harness.second)
        let coordinator = harness.coordinator
        #expect(await coordinatorWaitUntil { await coordinator.queueSnapshot().queued == [harness.second] })

        notifyGate.openUp()
        #expect(await harness.waitForNotify(.allRuns))

        #expect(await old.value == nil, "der alte Lauf endet")
        #expect(await fresh.value == Self.updated, "der frische Lauf bleibt unberührt (AO9-11)")
    }
}
