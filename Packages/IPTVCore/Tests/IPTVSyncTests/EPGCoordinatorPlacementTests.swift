import Foundation
import Testing
import IPTVModels
@testable import IPTVSync

/// Ein Adressspeicher, dessen `versions(entryID:)` beim n-ten Aufruf **anhält** (synchron, mit Frist), bis der Test ihn löst.
/// Bei einer Automatik steht dieser Aufruf in der Zulassung genau zwischen dem Lesen der Fassung und der Veröffentlichung
/// des Auftrags (§24.18 AK-3).
final class VersionReadHold: @unchecked Sendable {
    private let lock = NSLock()
    private var calls = 0
    private var releasedNormally = false
    private let holdAt: Int
    let reached = CoordinatorLatch()
    let release = CoordinatorLatch()

    init(holdAt: Int) { self.holdAt = holdAt }

    var callCount: Int { lock.withLock { calls } }
    var wasReleasedByTest: Bool { lock.withLock { releasedNormally } }

    func note() {
        let number = lock.withLock { () -> Int in
            calls += 1
            return calls
        }
        guard number == holdAt else { return }
        reached.openUp()
        let end = ContinuousClock.now + .seconds(15)
        // Ausgang beim Verlassen der Schleife einmalig festhalten: Eine verspätete
        // Freigabe nach Ablauf der Frist zählt so nicht mehr als rechtzeitig.
        var releasedInTime = false
        while ContinuousClock.now < end {
            if release.isOpen {
                releasedInTime = true
                break
            }
            usleep(2000)
        }
        lock.withLock { releasedNormally = releasedInTime }
    }
}

struct HoldingVersionsStore: EPGAddressStoring {
    let base: any EPGAddressStoring
    let hold: VersionReadHold

    func save(entryID: UUID, address: String, version: UUID) throws -> UUID {
        try base.save(entryID: entryID, address: address, version: version)
    }
    func load(entryID: UUID, version: UUID) throws -> String { try base.load(entryID: entryID, version: version) }
    func versionState(entryID: UUID, version: UUID) -> EPGAddressVersionState {
        base.versionState(entryID: entryID, version: version)
    }
    func versions(entryID: UUID) throws -> [UUID] {
        hold.note()
        return try base.versions(entryID: entryID)
    }
    func delete(entryID: UUID, version: UUID) throws { try base.delete(entryID: entryID, version: version) }
    func deleteAll(entryID: UUID) throws { try base.deleteAll(entryID: entryID) }
    func purgeVersions(ofEntries entryIDs: Set<UUID>) throws -> Int { try base.purgeVersions(ofEntries: entryIDs) }
    func markPending(entryID: UUID, version: UUID) throws { try base.markPending(entryID: entryID, version: version) }
    func clearPending(entryID: UUID, version: UUID) throws { try base.clearPending(entryID: entryID, version: version) }
    func pendingWrites() throws -> [(entryID: UUID, version: UUID)] { try base.pendingWrites() }
}

/// Die Naht `beforeChangeRowRead` des Caches (EPGOrder.swift): lässt die Lesung der Änderungszeilen **genau beim n-ten
/// Aufruf nach dem Scharfstellen** scheitern.
final class ScheduledRowReadFailure: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0
    private var failAt: Int?
    private var triggered = false
    struct Failure: Error {}

    func arm(failAt call: Int) {
        lock.withLock {
            count = 0
            failAt = call
            triggered = false
        }
    }

    func disarm() { lock.withLock { failAt = nil } }

    var didFail: Bool { lock.withLock { triggered } }

    func install(on cache: ChannelCacheRepository) {
        cache.setChangeRowReadProbeForTesting { [self] in try call() }
    }

    private func call() throws {
        let fails = lock.withLock { () -> Bool in
            count += 1
            let hit = count == failAt
            if hit { triggered = true }
            return hit
        }
        if fails { throw Failure() }
    }
}

/// B-905 PR 6c, Plan §24.17 K und §24.18 AK-3: Ein Wunsch schließt sich einem Lauf nur nach dessen **tatsächlichem** Zustand
/// an — nie nach einer Schätzung.
@Suite(.timeLimit(.minutes(3))) struct EPGCoordinatorPlacementTests {
    private struct PlacementRow {
        let stage: EPGJobStage
        let order: EPGAdmittedOrderBox.Order?
        let current: EPGCurrentVersion
        let expected: EPGWishPlacement
    }

    // MARK: - Die Tabelle

    @Test func wishPlacementTable() {
        let (v1, v2) = (UUID(), UUID())
        let admitted = EPGAdmittedOrderBox.Order(attemptID: UUID(), addressVersionID: v1)
        typealias Coordinator = EPGRefreshCoordinator
        let rows: [PlacementRow] = [
            PlacementRow(stage: .waiting, order: nil, current: .notVersioned, expected: .join),
            PlacementRow(stage: .waiting, order: nil, current: .readable(v2), expected: .join),
            PlacementRow(stage: .waiting, order: nil, current: .unreadable, expected: .join),
            PlacementRow(stage: .waiting, order: admitted, current: .readable(v2), expected: .join),
            PlacementRow(stage: .running, order: nil, current: .notVersioned, expected: .join),
            PlacementRow(stage: .running, order: nil, current: .readable(v1), expected: .joinPending),
            PlacementRow(stage: .running, order: nil, current: .readable(nil), expected: .joinPending),
            PlacementRow(stage: .running, order: nil, current: .unreadable, expected: .joinPending),
            PlacementRow(stage: .running, order: admitted, current: .notVersioned, expected: .join),
            PlacementRow(stage: .running, order: admitted, current: .readable(v1), expected: .join),
            PlacementRow(stage: .running, order: admitted, current: .readable(v2), expected: .followUp),
            PlacementRow(stage: .running, order: admitted, current: .readable(nil), expected: .followUp),
            PlacementRow(stage: .running, order: admitted, current: .unreadable, expected: .followUp),
            PlacementRow(stage: .revoked, order: nil, current: .notVersioned, expected: .followUp),
            PlacementRow(stage: .revoked, order: nil, current: .readable(v1), expected: .followUp),
            PlacementRow(stage: .revoked, order: admitted, current: .readable(v1), expected: .followUp),
            PlacementRow(stage: .revoked, order: admitted, current: .notVersioned, expected: .followUp),
        ]
        for row in rows {
            let (stage, order, current, expected) = (row.stage, row.order, row.current, row.expected)
            #expect(
                Coordinator.placement(stage: stage, admitted: order, current: current) == expected,
                "\(stage) \(order == nil ? "nicht angemeldet" : "angemeldet") \(current)"
            )
        }
        // §25 T4 (B-905 PR 7a): Eine Meldung zählt nur für einen Lauf, dessen Anmeldung VOR ihr lag (`notesAtAdmission < notes`).
        let beforeNote = EPGAdmittedOrderBox.Order(attemptID: UUID(), addressVersionID: v1, notesAtAdmission: 0)
        let afterNote = EPGAdmittedOrderBox.Order(attemptID: UUID(), addressVersionID: v1, notesAtAdmission: 1)
        #expect(Coordinator.placement(stage: .running, admitted: beforeNote, current: .readable(v1), notes: 1) == .followUp,
                "angemeldet vor der Meldung: alte Adresse, Folgeauftrag")
        #expect(Coordinator.placement(stage: .running, admitted: beforeNote, current: .readable(v1), notes: 2) == .followUp)
        #expect(Coordinator.placement(stage: .running, admitted: afterNote, current: .readable(v1), notes: 1) == .join,
                "angemeldet nach der Meldung: neue Adresse, Beitritt")
        #expect(Coordinator.placement(stage: .running, admitted: afterNote, current: .readable(v1), notes: 2) == .followUp,
                "eine zweite Meldung nach der Anmeldung")
        #expect(Coordinator.placement(stage: .running, admitted: beforeNote, current: .readable(v1), notes: 0) == .join, "keine Meldung (P-11)")
        #expect(Coordinator.placement(stage: .running, admitted: nil, current: .readable(v1), notes: 3) == .joinPending,
                "nicht angemeldet: die Meldung markiert ihn nie")
        #expect(Coordinator.placement(stage: .waiting, admitted: nil, current: .readable(v1), notes: 3) == .join, "wartend: beitretbar")
        #expect(Coordinator.placement(stage: .revoked, admitted: afterNote, current: .readable(v1), notes: 1) == .followUp)
        let unversioned = EPGAdmittedOrderBox.Order(attemptID: UUID(), addressVersionID: nil)
        #expect(Coordinator.placement(stage: .running, admitted: unversioned, current: .readable(nil)) == .join,
                "eine Quelle ohne Fassung trifft einen Lauf ohne Fassung")
        #expect(Coordinator.placement(stage: .running, admitted: unversioned, current: .unreadable) == .followUp,
                "nicht lesbar ist nie gleich")
    }

    // MARK: - K-4: ein wartender Lauf meldet sich mit der neuen Fassung an

    @Test func aWaitingJobAdmittedWithTheNewVersionTakesALateFollowUp() async throws {
        let world = try CoordinatorWorld()
        let first = try await world.addExternal(name: "Erste", host: "erste.example.test")
        let second = try await world.addExternal(name: "Zweite", host: "zweite.example.test")
        let (firstLatch, newLatch) = (CoordinatorLatch(), CoordinatorLatch())
        let coordinator = world.coordinator(download: world.download(hostLatches: [
            "erste.example.test": firstLatch, "zweite-neu.example.test": newLatch,
        ]))
        let (firstTarget, secondTarget) = (EPGRefreshTarget.external(entryID: first), EPGRefreshTarget.external(entryID: second))
        let running = Task { await coordinator.syncNow(firstTarget) }
        #expect(await coordinatorAwaitRunning(coordinator, firstTarget))
        let waiting = Task { await coordinator.syncNow(secondTarget) }
        #expect(await coordinatorWaitUntil { await coordinator.queueSnapshot().queued == [secondTarget] })
        try await EPGAddressChange(sources: world.device.repository, cache: world.cache)
            .setAddress(entryID: second, address: "https://zweite-neu.example.test/g.xml")

        // Der erste Lauf endet, der zweite startet und meldet sich mit der NEUEN Fassung an — der Folgewunsch kommt erst jetzt.
        firstLatch.openUp()
        #expect(await coordinatorWaitUntil {
            let admitted = await coordinator.runningAdmittedOrder()
            return await coordinator.queueSnapshot().running == secondTarget && admitted != nil
        })
        let late = Task { await coordinator.syncNow(secondTarget) }
        #expect(await coordinatorAwaitWishes(coordinator, secondTarget, 2), "der Wunsch schließt sich dem angemeldeten Lauf an")
        #expect(await coordinator.followUpCount(for: secondTarget) == 0)
        newLatch.openUp()

        _ = await running.value
        _ = await waiting.value
        guard case .updated? = await late.value else {
            Issue.record("der späte Wunsch bekam kein Ergebnis")
            return
        }
        #expect(world.recorder.downloads.map(\.host).sorted() == ["erste.example.test", "zweite-neu.example.test"],
                "genau ein Abruf der neuen Adresse")
    }

    // MARK: - K-5: ein Lauf, der noch am Quellentor wartet

    @Test func aWishBehindARunWaitingAtTheGateJoinsIt() async throws {
        let world = try CoordinatorWorld()
        let id = try await world.addExternal(name: "Alt", host: "alt.example.test")
        let target = EPGRefreshTarget.external(entryID: id)
        let coordinator = world.coordinator()
        let cache = world.cache
        // Das Tor der Quelle gehört dem Test: Der Lauf startet, meldet sich aber nicht an.
        let (first, again) = try await SourceWriteGate.withExclusiveAccess(sourceID: id, on: cache.sourceWriteGate) {
            let first = Task { await coordinator.syncNow(target) }
            #expect(await coordinatorAwaitRunning(coordinator, target))
            #expect(await coordinator.runningAdmittedOrder() == nil)
            // Eine Zeile der neuen Adresse trifft von einem anderen Gerät ein; danach kommt der zweite Wunsch.
            try await world.device.repository.setAddress(entryID: id, address: "https://neu.example.test/g.xml")
            let again = Task { await coordinator.syncNow(target) }
            #expect(await coordinatorAwaitWishes(coordinator, target, 2), "der zweite Wunsch ist beigetreten")
            #expect(await coordinator.followUpCount(for: target) == 0)
            return (first, again)
        }

        guard case .updated? = await first.value, case .updated? = await again.value else {
            Issue.record("einer der beiden Wünsche bekam kein Ergebnis")
            return
        }
        #expect(world.recorder.downloads.map(\.host) == ["neu.example.test"], "ein Abruf, der der neuen Adresse")
    }

    // MARK: - K-6: eine nicht lesbare Fassung ist nie gleich

    @Test func anUnreadableVersionNeverJoinsAnAdmittedRun() async throws {
        let setup = try await HandoverSetup()
        let old = await setup.startOld()
        // Nur die Fassung lässt sich beim Wunsch nicht lesen: Aufruf 1 ist `isEffective`, Aufruf 2 der Anschluss.
        let failure = ScheduledRowReadFailure()
        failure.install(on: setup.world.cache)
        failure.arm(failAt: 2)
        let wish = setup.wish()

        #expect(await setup.waitForFollowUps(1), "nicht lesbar heißt: nicht anschließen")
        failure.disarm()
        #expect(await setup.coordinator.wishCount(for: setup.target) == 1)
        setup.latch.openUp()

        _ = await old.value
        guard case .updated? = await wish.value else {
            Issue.record("der Wunsch lief nicht als Folgeauftrag")
            return
        }
        #expect(await setup.idle())
        #expect(setup.hosts == ["alt.example.test", "alt.example.test"])
    }

    // MARK: - K-5 und AK-3: zwischen Fassungslesung und Veröffentlichung

    /// Eine Automatik, deren Zulassung zwischen dem Lesen der Fassung und der Veröffentlichung anhält.
    private struct HeldAdmission {
        let setup: HandoverSetup
        let hold = VersionReadHold(holdAt: 3)
        let automatic: Task<[EPGRunReport], Never>

        init() async throws {
            let setup = try await HandoverSetup(holdNewHost: true)
            self.setup = setup
            setup.world.cache.setEPGAddressStoreForTesting(HoldingVersionsStore(base: setup.world.device.store, hold: hold))
            let (coordinator, now) = (setup.coordinator, CoordinatorWorld.now)
            automatic = Task { await coordinator.runAutomaticPass(activePlaylist: nil, network: .unmetered, now: now) }
        }
    }

    @Test func aPendingWishIsDecidedAgainstTheActualVersionAtPublication() async throws {
        let held = try await HeldAdmission()
        let setup = held.setup
        await held.hold.reached.waitIgnoringCancellation()
        #expect(await setup.coordinator.runningAdmittedOrder() == nil, "gelesen, aber noch nicht veröffentlicht")

        // Die Fassung ändert sich, nachdem der Lauf die alte gelesen hat; der Wunsch sieht schon die neue.
        try await setup.world.device.repository.setAddress(entryID: setup.id, address: "https://neu.example.test/g.xml")
        let wish = setup.wish()
        #expect(await coordinatorAwaitWishes(setup.coordinator, setup.target, 2), "vorläufig beigetreten")
        #expect(await setup.coordinator.followUpCount(for: setup.target) == 0)
        held.hold.release.openUp()

        let coordinator = setup.coordinator
        #expect(await coordinatorWaitUntil { await coordinator.runningAdmittedOrder() != nil }, "der Auftrag ist veröffentlicht")
        #expect(await setup.waitForFollowUps(1),
                "bei der Veröffentlichung entscheidet die tatsächliche Fassung: Der Wunsch geht an einen frischen Lauf")
        #expect(await coordinator.wishCount(for: setup.target) == 1)
        setup.latch.openUp()
        setup.newLatch.openUp()
        guard case .updated? = await wish.value else {
            Issue.record("der vorläufige Wunsch bekam das Ergebnis eines Laufs der alten Fassung")
            return
        }
        _ = await held.automatic.value
        #expect(await setup.idle())
    }

    @Test func aPendingWishOfAJobThatEndsUnadmittedRunsAsFollowUp() async throws {
        let world = try CoordinatorWorld()
        let id = try await world.addExternal(name: "Alt", host: "alt.example.test")
        let target = EPGRefreshTarget.external(entryID: id)
        // Hält die Automatik in der Zulassung nach `recheck` (Aufruf 3 von `versions`, B-961): Vorher konnte
        // `deleteAll` noch vor `recheck` greifen und den Lauf vor dem Beitritt des Wunschs beenden.
        let hold = VersionReadHold(holdAt: 3)
        world.cache.setEPGAddressStoreForTesting(HoldingVersionsStore(base: world.device.store, hold: hold))
        let coordinator = world.coordinator()
        let now = CoordinatorWorld.now
        let automatic = Task { await coordinator.runAutomaticPass(activePlaylist: nil, network: .unmetered, now: now) }
        defer { hold.release.openUp() }
        await hold.reached.waitIgnoringCancellation()
        #expect(hold.reached.isOpen, "Haltepunkt in der Zulassung nach recheck wurde erreicht")
        // Die Adresse verschwindet von diesem Gerät: Die Zulassung der Automatik wird verneint, der Lauf endet ohne Anmeldung.
        try world.device.store.deleteAll(entryID: id)
        let wish = Task { await coordinator.syncNow(target) }
        #expect(await coordinatorAwaitWishes(coordinator, target, 2), "vorläufig beigetreten")
        hold.release.openUp()

        _ = await automatic.value
        #expect(hold.wasReleasedByTest, "Haltepunkt wurde durch den Test freigegeben, nicht durch Fristablauf")
        let result = await wish.value
        #expect(result != .unavailable, "der Handwunsch bekam nicht das Ergebnis des Laufs, der nie angemeldet war")
        #expect(result != nil)
        #expect(await coordinatorWaitUntil { world.recorder.logs.count == 2 }, "zwei Läufe: der der Automatik und der des Wunschs")
    }

    // MARK: - „Abbrechen“ beendet auch vorläufige Wünsche

    @Test func aCancelBeforeThePublicationEndsThePendingWish() async throws {
        let held = try await HeldAdmission()
        let setup = held.setup
        await held.hold.reached.waitIgnoringCancellation()
        try await setup.world.device.repository.setAddress(entryID: setup.id, address: "https://neu.example.test/g.xml")
        let wish = setup.wish()
        #expect(await coordinatorAwaitWishes(setup.coordinator, setup.target, 2), "vorläufig beigetreten")

        // Das gezielte „Abbrechen“ kommt vor dem Veröffentlichungsrückruf.
        await setup.coordinator.cancel(setup.target)
        #expect(await wish.value == nil, "der vorläufige Wunsch endet mit „Abbrechen“")
        held.hold.release.openUp()
        setup.latch.openUp()
        setup.newLatch.openUp()

        _ = await held.automatic.value
        #expect(await setup.idle())
        #expect(await setup.coordinator.followUpCount(for: setup.target) == 0)
        #expect(setup.hosts.count <= 1, "kein Abruf für den abgebrochenen Wunsch: \(setup.hosts)")
    }

    @Test func aCancelAfterThePublicationEndsTheMovedWish() async throws {
        let held = try await HeldAdmission()
        let setup = held.setup
        await held.hold.reached.waitIgnoringCancellation()
        try await setup.world.device.repository.setAddress(entryID: setup.id, address: "https://neu.example.test/g.xml")
        let wish = setup.wish()
        #expect(await coordinatorAwaitWishes(setup.coordinator, setup.target, 2))
        held.hold.release.openUp()
        let coordinator = setup.coordinator
        #expect(await coordinatorWaitUntil { await coordinator.runningAdmittedOrder() != nil })
        #expect(await setup.waitForFollowUps(1), "der Veröffentlichungsrückruf hat den Wunsch eingereiht")
        let downloadsBefore = setup.world.recorder.downloadCount

        await coordinator.cancel(setup.target)

        #expect(await wish.value == nil)
        setup.latch.openUp()
        setup.newLatch.openUp()
        _ = await held.automatic.value
        #expect(await setup.idle())
        #expect(setup.world.recorder.downloadCount == downloadsBefore, "nach „Abbrechen“ startet kein Abruf mehr")
    }

    @Test func aReconcileRevocationKeepsThePendingWishMovedToAFollowUp() async throws {
        let held = try await HeldAdmission()
        let setup = held.setup
        await held.hold.reached.waitIgnoringCancellation()
        try await setup.world.device.repository.setAddress(entryID: setup.id, address: "https://neu.example.test/g.xml")
        let wish = setup.wish()
        #expect(await coordinatorAwaitWishes(setup.coordinator, setup.target, 2))
        held.hold.release.openUp()
        let coordinator = setup.coordinator
        #expect(await coordinatorWaitUntil { await coordinator.runningAdmittedOrder() != nil })
        #expect(await setup.waitForFollowUps(1))

        // Der Abgleich widerruft nur diesen einen Lauf; der eingereihte Wunsch bleibt.
        await coordinator.requestReconcile(playlists: [])
        let recorder = setup.world.recorder
        #expect(await coordinatorWaitUntil { recorder.downloadCount >= 2 }, "der Wunsch läuft nach dem Widerruf als frischer Lauf")
        setup.latch.openUp()
        setup.newLatch.openUp()

        guard case .updated? = await wish.value else {
            Issue.record("der Abgleich-Widerruf riss den Wunsch der neuen Fassung mit")
            return
        }
        _ = await held.automatic.value
        #expect(await setup.idle())
    }
}
