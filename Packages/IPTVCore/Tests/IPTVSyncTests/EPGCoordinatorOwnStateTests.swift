import Foundation
import Testing
import IPTVModels
@testable import IPTVSync

/// B-905 PR 6c, Plan §24.17 K-7 und §24.18 AK-4: Ein Wunsch wird nach **seinem eigenen** Zustand zugelassen und
/// übernommen — nie nach dem der Task, die ihn gerade weiterreicht.
@Suite(.timeLimit(.minutes(3))) struct EPGCoordinatorOwnStateTests {
    @Test func promotionChecksTheWishesOwnResetEpoch() async throws {
        let setup = try await HandoverSetup()
        let old = await setup.startOld()
        // Der Wunsch trägt eine eigene Reset-Sperre (ein anderes Fenster, ein anderer Test-Kontext).
        let own = ActivityQuiesce()
        let (coordinator, target) = (setup.coordinator, setup.target)
        let wish = Task { await ActivityQuiesce.$current.withValue(own) { await coordinator.syncNow(target) } }
        #expect(await setup.waitForFollowUps(1), "eine andere Sperre schließt sich dem Lauf nicht an")
        own.engage()
        own.release()
        setup.latch.openUp()

        _ = await old.value
        #expect(await wish.value == nil, "ein Reset seit dem Eintragen: Der Wunsch wird bei der Übernahme abgewiesen")
        #expect(await setup.idle())
        #expect(setup.hosts == ["alt.example.test"], "kein zweiter Abruf")
    }

    @Test func aRetiredCoordinatorPromotesNothing() async throws {
        let setup = try await HandoverSetup()
        let old = await setup.startOld()
        try await setup.changeAddress(to: "neu.example.test")
        let follow = setup.wish()
        #expect(await setup.waitForFollowUps(1))

        setup.coordinator.markRetired(true)
        setup.latch.openUp()

        _ = await old.value
        #expect(await follow.value == nil)
        #expect(await setup.idle())
        #expect(setup.hosts == ["alt.example.test"])
        #expect(await setup.coordinator.followUpCount(for: setup.target) == 0)
    }

    // MARK: - AK-4: Reset an beiden Übergängen

    @Test func aWishAfterAFullResetNeverJoinsTheOverrunRun() async throws {
        let setup = try await HandoverSetup()
        let quiesce = ActivityQuiesce()
        let (coordinator, target) = (setup.coordinator, setup.target)
        let old = Task { await ActivityQuiesce.$current.withValue(quiesce) { await coordinator.syncNow(target) } }
        #expect(await coordinatorAwaitRunning(coordinator, target))
        #expect(await setup.waitAdmitted())
        // Ein vollständig durchlaufener Reset: gesperrt, freigegeben — der laufende Lauf ist überholt.
        quiesce.engage()
        quiesce.release()

        let fresh = Task { await ActivityQuiesce.$current.withValue(quiesce) { await coordinator.syncNow(target) } }
        #expect(await setup.waitForFollowUps(1), "ein überholter Lauf nimmt keinen Wunsch der neuen Epoche an")
        setup.latch.openUp()

        #expect(await old.value == nil, "der Lauf vor dem Reset endet ohne Ergebnis")
        guard case .updated? = await fresh.value else {
            Issue.record("der Wunsch nach dem Reset schloss sich dem überholten Lauf an")
            return
        }
        #expect(await setup.idle())
        #expect(setup.hosts == ["alt.example.test", "alt.example.test"], "ein frischer Lauf")
    }

    @Test func aFollowUpAcrossAFullResetIsDropped() async throws {
        let setup = try await HandoverSetup()
        let quiesce = ActivityQuiesce()
        let (coordinator, target) = (setup.coordinator, setup.target)
        let old = Task { await ActivityQuiesce.$current.withValue(quiesce) { await coordinator.syncNow(target) } }
        #expect(await coordinatorAwaitRunning(coordinator, target))
        #expect(await setup.waitAdmitted())
        try await setup.changeAddress(to: "neu.example.test")
        let follow = Task { await ActivityQuiesce.$current.withValue(quiesce) { await coordinator.syncNow(target) } }
        #expect(await setup.waitForFollowUps(1))
        quiesce.engage()
        quiesce.release()
        setup.latch.openUp()

        _ = await old.value
        #expect(await follow.value == nil, "der Folgeauftrag gehört zur Epoche vor dem Reset")
        #expect(await setup.idle())
        #expect(setup.hosts == ["alt.example.test"])
    }

    @Test func aSyncWithAStaleResetEpochNeverStarts() async throws {
        // Der automatische Folgeabruf der Fassade trägt die Epoche vom Einstieg: Lief seither ein Reset, startet nichts.
        let setup = try await HandoverSetup()
        let quiesce = ActivityQuiesce()
        let epochAtEntry = quiesce.epoch
        quiesce.engage()
        quiesce.release()
        let (coordinator, target) = (setup.coordinator, setup.target)

        let result = await ActivityQuiesce.$current.withValue(quiesce) {
            await coordinator.syncNow(target, epoch: epochAtEntry)
        }

        #expect(result == nil)
        #expect(setup.world.recorder.downloadCount == 0)
        #expect(await coordinator.queueSnapshot().running == nil)
    }
}

/// B-905 PR 6c, §24.18 AK-1: Die Registry legt auch einen leeren Koordinator still, und die erste Jobreservierung prüft
/// gegen „ersetzt“. Nur diese Suite ruft `shared`; sie läuft nacheinander, weil ein Containerwechsel das Register leert.
@Suite(.serialized, .timeLimit(.minutes(3))) struct EPGCoordinatorRegistryReleaseTests {
    @Test func anOldReferenceAfterReleaseTakesNoWorkAnymore() async throws {
        let world = try CoordinatorWorld()
        let id = try await world.addExternal(name: "Alt", host: "alt.example.test")
        let old = EPGRefreshCoordinator.shared(container: world.container, dependencies: world.dependencies())
        EPGRefreshCoordinator.release(container: world.container)
        #expect(old.isRetired, "auch ein leerer Koordinator ist stillgelegt")

        let result = await old.syncNow(.external(entryID: id))

        #expect(result == nil)
        #expect(world.recorder.downloadCount == 0, "kein Abruf auf einem unregistrierten Koordinator")
        #expect(await old.queueSnapshot().running == nil)
    }

    @Test func aNewLookupAfterReleaseIsANewCoordinatorAndTheOldOneStaysRetired() async throws {
        let world = try CoordinatorWorld()
        let old = EPGRefreshCoordinator.shared(container: world.container, dependencies: world.dependencies())
        EPGRefreshCoordinator.release(container: world.container)
        let fresh = EPGRefreshCoordinator.shared(container: world.container, dependencies: world.dependencies())
        defer { EPGRefreshCoordinator.release(container: world.container) }

        #expect(fresh !== old)
        #expect(old.isRetired)
        #expect(!fresh.isRetired)
    }

    @Test func aBusyCoordinatorIsRevivedByTheNextLookupAndNeverRunsTwoFetches() async throws {
        let world = try CoordinatorWorld()
        let id = try await world.addExternal(name: "Alt", host: "alt.example.test")
        let target = EPGRefreshTarget.external(entryID: id)
        let latch = CoordinatorLatch()
        let old = EPGRefreshCoordinator.shared(
            container: world.container, dependencies: world.dependencies(download: world.download(latch: latch))
        )
        defer { EPGRefreshCoordinator.release(container: world.container) }
        let first = Task { await old.syncNow(target) }
        #expect(await coordinatorAwaitRunning(old, target))
        EPGRefreshCoordinator.release(container: world.container)
        #expect(old.isRetired)

        // Der Container kehrt zurück, solange sein Lauf noch endet: derselbe Koordinator, wiederbelebt — nie ein Zweiter.
        // (Ob der angeordnete Abbruch des Laufs vor oder nach der Wiederbelebung ankommt, entscheidet die Aufgabenreihenfolge;
        // beides ist zulässig. Es läuft nie mehr als ein Abruf zur Zeit.)
        let back = EPGRefreshCoordinator.shared(container: world.container, dependencies: world.dependencies())
        #expect(back === old)
        #expect(!old.isRetired)
        let second = Task { await back.syncNow(target) }
        latch.openUp()

        _ = await first.value
        _ = await second.value
        #expect(world.recorder.maxInFlight <= 1)
    }

    @Test func theFirstJobReservationChecksAgainstRetirement() async throws {
        let world = try CoordinatorWorld()
        let coordinator = world.coordinator()
        #expect(await coordinator.reserveJobSlot(), "nicht ersetzt: Die Reservierung gelingt")
        coordinator.markRetired(true)
        #expect(await coordinator.reserveJobSlot() == false, "ersetzt: keine Reservierung")
    }
}
