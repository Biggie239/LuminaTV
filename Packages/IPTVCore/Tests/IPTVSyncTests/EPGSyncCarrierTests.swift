import Foundation
import Testing
@testable import IPTVSync

/// B-905 PR 9, Plan §26.4/§26.14: der Träger mit seinen Tragescheinen und den Ereignissen des Systems — ohne Koordinator,
/// die Systemzugriffe sind Aufzeichner.
@Suite(.timeLimit(.minutes(3))) struct EPGSyncCarrierTests {
    private struct Probe {
        let carrier: EPGSyncCarrier
        let log = CarriageLog()

        init(offered: Bool = true, accept: Bool = true, installHooks: Bool = true) {
            carrier = EPGSyncCarrier(isOffered: { offered })
            if installHooks { carrier.install(.recording(log, accept: accept)) }
        }

        /// Ein offener Trageschein; `release` beendet ihn.
        func lease() -> (release: CoordinatorLatch, task: Task<Void, Never>) {
            let latch = CoordinatorLatch()
            let carrier = carrier
            return (latch, Task { _ = await carrier.carry { try? await latch.wait() } })
        }

        func waitSubmitted(_ count: Int = 1) async -> Bool { await log.waitFor(prefix: "submit:", count: count) }
    }

    // MARK: - Anmelden (AO9-8)

    @Test func theFirstLeaseInTheForegroundRegistersOneSystemTaskWithAFreshIdentifier() async {
        let probe = Probe()
        let lease = probe.lease()
        #expect(await probe.waitSubmitted())
        let id = probe.log.firstSubmittedID ?? ""
        #expect(id.hasPrefix(EPGSyncCarrier.identifierPrefix), "passt zum Platzhalter in der Info.plist")
        #expect(UUID(uuidString: String(id.dropFirst(EPGSyncCarrier.identifierPrefix.count))) != nil, "frische UUID")
        lease.release.openUp()
        await lease.task.value
    }

    @Test func twoCarriedSyncsShareOneSystemTask() async {
        let probe = Probe()
        let first = probe.lease()
        #expect(await probe.waitSubmitted())
        let id = probe.log.firstSubmittedID ?? ""
        #expect(probe.carrier.systemDidStart(id: id))
        let second = probe.lease()
        #expect(await coordinatorWaitUntil { probe.carrier.snapshot().leases == 2 })

        #expect(probe.log.count(prefix: "submit:") == 1, "ein Auftrag, nicht zwei")
        first.release.openUp()
        await first.task.value
        #expect(probe.log.count(prefix: "complete:") == 0, "der Auftrag lebt, solange ein Schein offen ist")
        second.release.openUp()
        await second.task.value
        #expect(probe.log.events.filter { $0.hasPrefix("complete:") } == ["complete:\(id):true"], "genau ein Abschluss")
    }

    @Test func theSystemTaskEndsWithTheLastLease() async {
        let probe = Probe()
        let lease = probe.lease()
        #expect(await probe.waitSubmitted())
        let id = probe.log.firstSubmittedID ?? ""
        #expect(probe.carrier.systemDidStart(id: id))

        lease.release.openUp()
        await lease.task.value

        #expect(probe.log.events.contains("complete:\(id):true"))
        let snapshot = probe.carrier.snapshot()
        #expect(snapshot.leases == 0)
        #expect(snapshot.carrier == nil)
        #expect(snapshot.registered == nil)
    }

    @Test func cancellingACarriedSyncReleasesTheLease() async {
        let probe = Probe()
        let lease = probe.lease()
        #expect(await probe.waitSubmitted())
        let id = probe.log.firstSubmittedID ?? ""
        #expect(probe.carrier.systemDidStart(id: id))

        lease.task.cancel()
        await lease.task.value

        #expect(probe.carrier.snapshot().leases == 0, "ein abgebrochener Wunsch gibt den Schein frei")
        #expect(probe.log.events.contains("complete:\(id):true"))
    }

    @Test func afterAnExpiryOnlyANewLeaseRegistersAgain() async {
        let probe = Probe()
        let first = probe.lease()
        #expect(await probe.waitSubmitted())
        let firstID = probe.log.firstSubmittedID ?? ""
        #expect(probe.carrier.systemDidStart(id: firstID))
        probe.carrier.systemDidExpire(id: firstID)
        #expect(probe.log.events.contains("complete:\(firstID):false"))
        #expect(probe.log.count(prefix: "submit:") == 1, "keine selbsttätige Neuanmeldung")

        let second = probe.lease()
        #expect(await probe.waitSubmitted(2), "ein neuer Knopfdruck im Vordergrund darf neu anmelden")
        first.release.openUp()
        second.release.openUp()
        await first.task.value
        await second.task.value
    }

    @Test func aFailedRegistrationLeavesNoIdentifier() async {
        let probe = Probe(accept: false)
        let lease = probe.lease()
        #expect(await probe.waitSubmitted())
        #expect(await coordinatorWaitUntil { probe.carrier.snapshot().registered == nil })
        #expect(probe.carrier.systemDidStart(id: probe.log.firstSubmittedID ?? "") == false)
        lease.release.openUp()
        await lease.task.value
    }

    @Test(arguments: [false, true])
    func aClosedSwitchOrMissingHooksNeverRegisterButCarryPassesThrough(missingHooks: Bool) async {
        let probe = missingHooks ? Probe(installHooks: false) : Probe(offered: false)

        let value = await probe.carrier.carry { 42 }

        #expect(value == 42, "die Arbeit läuft wie ohne Träger")
        #expect(probe.log.count(prefix: "submit:") == 0)
        #expect(probe.carrier.snapshot().registered == nil)
    }

    // MARK: - AO9-5: Schein im Hintergrund

    @Test func aLeaseBegunInBackgroundWithoutCarrierNeverStartsARun() async {
        let probe = Probe()
        probe.carrier.appPhaseChanged(isBackground: true)
        let called = CarriageLog()

        let value: Int? = await probe.carrier.carry {
            called.add("work")
            return 1
        }

        #expect(value == nil)
        #expect(called.events.isEmpty, "die Arbeit wird nicht aufgerufen")
        #expect(probe.carrier.snapshot().leases == 0, "kein Schein bleibt hängen")
        #expect(probe.log.count(prefix: "submit:") == 0, "im Hintergrund wird nie angemeldet")
    }

    // MARK: - G-6: später Start

    @Test(arguments: ["workFinished", "backgroundWithoutCarrier", "foreignID"])
    func aLateAttachIsCompletedAtOnce(_ scenario: String) async {
        let probe = Probe()
        let lease = probe.lease()
        #expect(await probe.waitSubmitted())
        let id = probe.log.firstSubmittedID ?? ""
        var attachID = id
        switch scenario {
        case "workFinished":
            lease.release.openUp()
            await lease.task.value
        case "backgroundWithoutCarrier":
            probe.carrier.appPhaseChanged(isBackground: true)
        default:
            attachID = "de.lokalwerk.iptv.ios.epgsync.FREMD"
        }

        #expect(probe.carrier.systemDidStart(id: attachID) == false, "der Adapter schließt den Auftrag sofort ab")

        #expect(probe.carrier.snapshot().carrier == nil, "kein Zustand entsteht")
        lease.release.openUp()
        await lease.task.value
    }

    // MARK: - G-7: veralteter Ablauf-Handler

    @Test func aStaleExpiryChangesNothing() async {
        let probe = Probe()
        let first = probe.lease()
        #expect(await probe.waitSubmitted())
        let firstID = probe.log.firstSubmittedID ?? ""
        #expect(probe.carrier.systemDidStart(id: firstID))
        probe.carrier.systemDidExpire(id: firstID)
        let second = probe.lease()
        #expect(await probe.waitSubmitted(2))
        let secondID = probe.log.events.filter { $0.hasPrefix("submit:") }.last.map { String($0.dropFirst(7)) } ?? ""
        #expect(probe.carrier.systemDidStart(id: secondID))
        let before = probe.log.events

        probe.carrier.systemDidExpire(id: firstID)

        #expect(probe.carrier.snapshot().carrier == secondID, "der neue Träger bleibt")
        #expect(probe.log.events.filter { $0.hasPrefix("raise:") || $0.hasPrefix("notify:") }
            == before.filter { $0.hasPrefix("raise:") || $0.hasPrefix("notify:") }, "keine Wirkung auf die Läufe")
        first.release.openUp()
        second.release.openUp()
        await first.task.value
        await second.task.value
    }

    // MARK: - AO9-4: Reihenfolge Ablauf → Epochen → Abbruch → Abschluss

    @Test func anExpiryInBackgroundRaisesTheEpochsBeforeTheCancelAndTheCompletion() async {
        let probe = Probe()
        let lease = probe.lease()
        #expect(await probe.waitSubmitted())
        let id = probe.log.firstSubmittedID ?? ""
        #expect(probe.carrier.systemDidStart(id: id))
        probe.carrier.appPhaseChanged(isBackground: true)
        #expect(await probe.log.waitFor(prefix: "notify:uncarried"))

        probe.carrier.systemDidExpire(id: id)
        // Synchron, noch bevor irgendetwas anderes lief: die Epochen sind angehoben.
        #expect(probe.log.events.last == "raise:all", "das Anheben läuft im Handler selbst")
        #expect(await probe.log.waitFor(prefix: "complete:"))

        let events = probe.log.events
        let raise = events.lastIndex(of: "raise:all") ?? -1
        let notify = events.lastIndex(of: "notify:all") ?? -1
        let complete = events.firstIndex(of: "complete:\(id):false") ?? -1
        #expect(raise < notify && notify < complete, "erst Epochen, dann Abbruch, zuletzt der Abschluss: \(events)")
        lease.release.openUp()
        await lease.task.value
    }

    @Test func theLastLeaseEndingInBackgroundEndsEverythingBeforeTheCompletion() async {
        let probe = Probe()
        let lease = probe.lease()
        #expect(await probe.waitSubmitted())
        let id = probe.log.firstSubmittedID ?? ""
        #expect(probe.carrier.systemDidStart(id: id))
        probe.carrier.appPhaseChanged(isBackground: true)
        #expect(await probe.log.waitFor(prefix: "notify:uncarried"))

        lease.release.openUp()
        await lease.task.value
        #expect(await probe.log.waitFor(prefix: "complete:"))

        let events = probe.log.events
        #expect((events.lastIndex(of: "notify:all") ?? -1) < (events.firstIndex(of: "complete:\(id):true") ?? -1),
                "AO9-3: im Hintergrund endet alles, bevor der Auftrag abgeschlossen wird: \(events)")
    }

    // MARK: - Fortschritt

    @Test func carriedRunEventsReachTheSystemDisplayWithoutEverFalling() async {
        let probe = Probe()
        let lease = probe.lease()
        #expect(await probe.waitSubmitted())
        let id = probe.log.firstSubmittedID ?? ""
        #expect(probe.carrier.systemDidStart(id: id))
        let run = UUID()
        let other = UUID()

        probe.carrier.runDidChange(EPGCarriedRunEvent(runID: run, count: 12_400, isFinished: false))
        probe.carrier.runDidChange(EPGCarriedRunEvent(runID: run, count: 12_400, isFinished: true))
        probe.carrier.runDidChange(EPGCarriedRunEvent(runID: other, count: 0, isFinished: false))
        probe.carrier.runDidChange(EPGCarriedRunEvent(runID: run, count: 100, isFinished: false))

        let shown = probe.log.displays
        #expect(shown.last?.programmes == 12_400)
        #expect(zip(shown, shown.dropFirst()).allSatisfy { $0.completedUnits <= $1.completedUnits }, "die Anzeige fällt nie")
        lease.release.openUp()
        await lease.task.value
    }
}
