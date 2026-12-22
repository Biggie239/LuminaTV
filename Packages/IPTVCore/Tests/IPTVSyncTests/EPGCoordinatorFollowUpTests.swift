import Foundation
import Testing
import IPTVModels
@testable import IPTVSync

/// B-905 PR 6c, Plan §24.15 A-3: Ein Folgeabruf nach einem Adresswechsel ist **an die Fassung gebunden** — er schließt sich nie
/// einem laufenden Lauf der alten Fassung an, sondern läuft nach dessen Ende genau einmal mit der neuen Adresse.
@Suite struct EPGCoordinatorFollowUpTests {
    private struct Setup {
        let world: CoordinatorWorld
        let latch = CoordinatorLatch()
        let coordinator: EPGRefreshCoordinator
        let id: UUID
        let change: EPGAddressChange
        var target: EPGRefreshTarget { .external(entryID: id) }

        init() async throws {
            world = try CoordinatorWorld()
            id = try await world.addExternal(name: "Alt", host: "alt.example.test")
            coordinator = world.coordinator(download: world.download(latch: latch, latchedHost: "alt.example.test"))
            change = EPGAddressChange(sources: world.device.repository, cache: world.cache)
        }

        func startOld() async -> Task<EPGRunResult?, Never> {
            let task = Task { await coordinator.syncNow(target) }
            _ = await coordinatorAwaitRunning(coordinator, target)
            // „Läuft“ allein sagt nicht, dass der Lauf die alte Adresse gelesen hat: Erst die Anmeldung belegt es (Plan §24.18 AK-3).
            let coordinator = coordinator
            _ = await coordinatorWaitUntil { await coordinator.runningAdmittedOrder() != nil }
            let recorder = world.recorder
            _ = await coordinatorWaitUntil { recorder.downloadCount >= 1 }
            return task
        }

        func changeAddress(to host: String) async throws {
            try await change.setAddress(entryID: id, address: "https://\(host)/guide.xml")
        }

        func idle() async -> Bool {
            let coordinator = coordinator
            return await coordinatorWaitUntil {
                let snapshot = await coordinator.queueSnapshot()
                return snapshot.running == nil && snapshot.queued.isEmpty
            }
        }
    }

    @Test func aSyncAfterAnAddressChangeNeverJoinsAnOldFetch() async throws {
        let setup = try await Setup()
        let old = await setup.startOld()
        #expect(setup.world.recorder.downloads.map(\.host) == ["alt.example.test"])

        try await setup.changeAddress(to: "neu.example.test")
        let follow = Task { await setup.coordinator.syncNow(setup.target) }
        let coordinator = setup.coordinator
        let target = setup.target
        #expect(await coordinatorWaitUntil { await coordinator.followUpCount(for: target) == 1 })
        #expect(await coordinator.wishCount(for: target) == 1, "der alte Lauf trägt nur seinen eigenen Wunsch")
        setup.latch.openUp()

        #expect(await old.value == .superseded)
        guard case .updated? = await follow.value else {
            Issue.record("der Folgeabruf lieferte kein Ergebnis der neuen Fassung")
            return
        }
        #expect(await setup.idle())
        #expect(setup.world.recorder.downloads.map(\.host) == ["alt.example.test", "neu.example.test"])
    }

    @Test func twoFollowUpsOfTheNewVersionShareOneFetch() async throws {
        let setup = try await Setup()
        let old = await setup.startOld()
        try await setup.changeAddress(to: "neu.example.test")
        let first = Task { await setup.coordinator.syncNow(setup.target) }
        let second = Task { await setup.coordinator.syncNow(setup.target) }
        let coordinator = setup.coordinator
        let target = setup.target
        #expect(await coordinatorWaitUntil { await coordinator.followUpCount(for: target) == 2 })
        setup.latch.openUp()

        _ = await old.value
        _ = await first.value
        _ = await second.value
        #expect(await setup.idle())
        #expect(setup.world.recorder.downloads.map(\.host) == ["alt.example.test", "neu.example.test"], "ein Abruf für beide")
    }

    @Test func aWithdrawnFollowUpNeverRuns() async throws {
        let setup = try await Setup()
        let old = await setup.startOld()
        try await setup.changeAddress(to: "neu.example.test")
        let follow = Task { await setup.coordinator.syncNow(setup.target) }
        let coordinator = setup.coordinator
        let target = setup.target
        #expect(await coordinatorWaitUntil { await coordinator.followUpCount(for: target) == 1 })

        follow.cancel()
        #expect(await follow.value == nil)
        #expect(await coordinator.followUpCount(for: target) == 0, "der Rückzug entfernt den Folgeauftrag")
        setup.latch.openUp()

        _ = await old.value
        #expect(await setup.idle())
        #expect(setup.world.recorder.downloads.map(\.host) == ["alt.example.test"], "kein Abruf der neuen Adresse")
    }

    @Test func cancelDropsAWaitingFollowUp() async throws {
        let setup = try await Setup()
        let old = await setup.startOld()
        try await setup.changeAddress(to: "neu.example.test")
        let follow = Task { await setup.coordinator.syncNow(setup.target) }
        let coordinator = setup.coordinator
        let target = setup.target
        #expect(await coordinatorWaitUntil { await coordinator.followUpCount(for: target) == 1 })

        await coordinator.cancel(target)

        #expect(await follow.value == nil)
        #expect(await old.value == nil)
        #expect(await setup.idle())
        #expect(setup.world.recorder.downloads.map(\.host) == ["alt.example.test"])
    }

    @Test func aFollowUpAfterTheBackgroundNeverStarts() async throws {
        let setup = try await Setup()
        let old = await setup.startOld()
        try await setup.changeAddress(to: "neu.example.test")
        let since = await setup.coordinator.backgroundEpoch
        let follow = Task { await setup.coordinator.syncNow(setup.target, since: since) }
        let coordinator = setup.coordinator
        let target = setup.target
        #expect(await coordinatorWaitUntil { await coordinator.followUpCount(for: target) == 1 })

        await coordinator.appDidEnterBackground()

        #expect(await follow.value == nil)
        _ = await old.value
        #expect(await setup.idle())
        #expect(setup.world.recorder.downloads.map(\.host) == ["alt.example.test"])
    }

    @Test func aWaitingJobTakesTheNewVersionWithoutAFollowUp() async throws {
        // Ein Lauf, der noch wartet, hat die Adresse nicht gelesen: Ein Wunsch der neuen Fassung schließt sich ihm an.
        let world = try CoordinatorWorld()
        let first = try await world.addExternal(name: "Erste", host: "erste.example.test")
        let second = try await world.addExternal(name: "Zweite", host: "zweite.example.test")
        let latch = CoordinatorLatch()
        let coordinator = world.coordinator(download: world.download(latch: latch, latchedHost: "erste.example.test"))
        let running = Task { await coordinator.syncNow(.external(entryID: first)) }
        #expect(await coordinatorAwaitRunning(coordinator, .external(entryID: first)))
        let waiting = Task { await coordinator.syncNow(.external(entryID: second)) }
        #expect(await coordinatorWaitUntil { await coordinator.queueSnapshot().queued == [.external(entryID: second)] })

        try await EPGAddressChange(sources: world.device.repository, cache: world.cache)
            .setAddress(entryID: second, address: "https://zweite-neu.example.test/g.xml")
        let again = Task { await coordinator.syncNow(.external(entryID: second)) }
        #expect(await coordinatorAwaitWishes(coordinator, .external(entryID: second), 2))
        #expect(await coordinator.followUpCount(for: .external(entryID: second)) == 0)
        latch.openUp()

        _ = await running.value
        _ = await waiting.value
        _ = await again.value
        #expect(world.recorder.downloads.map(\.host).sorted() == ["erste.example.test", "zweite-neu.example.test"])
    }
}
