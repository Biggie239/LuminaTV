import Foundation
import Testing
import IPTVModels
@testable import IPTVSync

/// Gerüst der Übergabe-Tests: eine Quelle „alt“, deren Abruf am Riegel hält, der Koordinator ihres Containers und der
/// Adresswechsel. `ignoringCancellation`: Der Riegel endet nicht mit dem Abbruch (ein zu spät abgebrochener Abruf).
struct HandoverSetup {
    let world: CoordinatorWorld
    let latch = CoordinatorLatch()
    /// Nur mit `holdNewHost`: ein Riegel für den Abruf der neuen Adresse (`neu.example.test`).
    let newLatch = CoordinatorLatch()
    let coordinator: EPGRefreshCoordinator
    let id: UUID
    let change: EPGAddressChange
    static let oldHost = "alt.example.test"
    var target: EPGRefreshTarget { .external(entryID: id) }
    var hosts: [String] { world.recorder.downloads.map(\.host) }

    init(ignoringCancellation: Bool = false, holdNewHost: Bool = false) async throws {
        world = try CoordinatorWorld()
        id = try await world.addExternal(name: "Alt", host: Self.oldHost)
        var latches = [Self.oldHost: latch]
        if holdNewHost { latches["neu.example.test"] = newLatch }
        coordinator = world.coordinator(download: world.download(
            hostLatches: latches, ignoringCancellation: ignoringCancellation ? [Self.oldHost] : []
        ))
        change = EPGAddressChange(sources: world.device.repository, cache: world.cache)
    }

    /// Der Lauf der alten Adresse: gestartet, angemeldet, am Riegel.
    func startOld() async -> Task<EPGRunResult?, Never> {
        let task = Task { await coordinator.syncNow(target) }
        _ = await coordinatorAwaitRunning(coordinator, target)
        _ = await waitAdmitted()
        _ = await waitOldDownloadStarted()
        return task
    }

    /// Der Abruf der alten Adresse hat begonnen (er steht in den Abrufen). Das Anmelden allein garantiert das nicht.
    func waitOldDownloadStarted() async -> Bool {
        let recorder = world.recorder
        return await coordinatorWaitUntil { recorder.downloadCount >= 1 }
    }

    func waitAdmitted() async -> Bool {
        let coordinator = coordinator
        return await coordinatorWaitUntil { await coordinator.runningAdmittedOrder() != nil }
    }

    func changeAddress(to host: String) async throws {
        try await change.setAddress(entryID: id, address: "https://\(host)/guide.xml")
    }

    func wish() -> Task<EPGRunResult?, Never> { Task { await coordinator.syncNow(target) } }

    func waitForFollowUps(_ count: Int) async -> Bool {
        let (coordinator, target) = (coordinator, target)
        return await coordinatorWaitUntil { await coordinator.followUpCount(for: target) == count }
    }

    func idle() async -> Bool {
        let coordinator = coordinator
        return await coordinatorWaitUntil {
            let snapshot = await coordinator.queueSnapshot()
            return snapshot.running == nil && snapshot.queued.isEmpty
        }
    }

    func finishedWithUpdate() async -> Bool {
        let (coordinator, target) = (coordinator, target)
        return await coordinatorWaitUntil {
            if case .finished(.updated)? = await coordinator.status()[target]?.phase { return true }
            return false
        }
    }
}

/// B-905 PR 6c, Plan §24.17 K und §24.18 AK-2: Ein vorgemerkter Folgeauftrag überlebt jeden Weg, auf dem der alte Lauf
/// endet — Abgleich, Rückzug, „Abbrechen“ —, und wird genau einmal übergeben.
@Suite(.timeLimit(.minutes(3))) struct EPGCoordinatorHandoverTests {
    // MARK: - K-1: der produktive Abgleich widerruft den alten Lauf

    @Test func aFollowUpSurvivesTheReconcileRevokingTheOldRun() async throws {
        let latch = CoordinatorLatch()
        let ctx = try FormsFixture(latch: latch, latchedHost: "alt.example.test")
        let id = try await ctx.addOwn("Alt", host: "alt.example.test")
        let target = EPGRefreshTarget.external(entryID: id)
        let coordinator = ctx.coordinator
        let old = Task { try await ctx.actions.syncNow(target, proceed: FormsFixture.allow) }
        #expect(await coordinatorAwaitRunning(coordinator, target))
        #expect(await coordinatorWaitUntil { await coordinator.runningAdmittedOrder() != nil })
        // Erst wenn der alte Abruf begonnen hat, ist „alt“ in den Abrufen sicher (B-986): Anmelden allein reicht nicht.
        #expect(await ctx.waitForDownloads(1))

        // Der echte Fassadenaufruf startet den Folgeabruf selbst (N-6); der Abgleich kommt wie in der App aus der Zeile.
        try await ctx.actions.setAddress(
            entryID: id, address: "https://neu.example.test/g.xml", legacyPlaylist: nil, adoptionName: "",
            proceed: FormsFixture.allow
        )
        #expect(await coordinatorWaitUntil { await coordinator.followUpCount(for: target) == 1 })
        await coordinator.requestReconcile(playlists: [])

        #expect(try await old.value == nil, "der Abgleich widerruft den alten Lauf")
        #expect(await ctx.waitForDownloads(2))
        #expect(await ctx.waitForIdle())
        #expect(ctx.recorder.downloads.map(\.host) == ["alt.example.test", "neu.example.test"])
        if case .finished(.updated)? = await coordinator.status()[target]?.phase {} else {
            Issue.record("der Folgeabruf der neuen Adresse endete nicht mit einem Programmstand")
        }
    }

    @Test func twoFollowUpsAfterTheReconcileShareOneFetch() async throws {
        let latch = CoordinatorLatch()
        let ctx = try FormsFixture(latch: latch, latchedHost: "alt.example.test")
        let id = try await ctx.addOwn("Alt", host: "alt.example.test")
        let target = EPGRefreshTarget.external(entryID: id)
        let coordinator = ctx.coordinator
        let old = Task { try await ctx.actions.syncNow(target, proceed: FormsFixture.allow) }
        #expect(await coordinatorAwaitRunning(coordinator, target))
        #expect(await coordinatorWaitUntil { await coordinator.runningAdmittedOrder() != nil })
        // Erst wenn der alte Abruf begonnen hat, ist „alt“ in den Abrufen sicher (B-986): Anmelden allein reicht nicht.
        #expect(await ctx.waitForDownloads(1))

        try await ctx.actions.setAddress(
            entryID: id, address: "https://neu.example.test/g.xml", legacyPlaylist: nil, adoptionName: "",
            proceed: FormsFixture.allow
        )
        let byHand = Task { try await ctx.actions.syncNow(target, proceed: FormsFixture.allow) }
        #expect(await coordinatorWaitUntil { await coordinator.followUpCount(for: target) == 2 })
        await coordinator.requestReconcile(playlists: [])

        #expect(try await old.value == nil)
        guard case .updated? = try await byHand.value else {
            Issue.record("der Handwunsch bekam kein Ergebnis der neuen Fassung")
            return
        }
        #expect(await ctx.waitForIdle())
        #expect(ctx.recorder.downloads.map(\.host) == ["alt.example.test", "neu.example.test"], "ein Abruf für beide")
    }

    @Test func aRemoteAddressRowFollowUpSurvivesTheReconcile() async throws {
        // Die Zeile der neuen Adresse kommt von einem anderen Gerät (ohne Tor): Handwunsch → Folgeauftrag, Abgleich → Widerruf.
        let setup = try await HandoverSetup()
        let old = await setup.startOld()
        try await setup.world.device.repository.setAddress(entryID: setup.id, address: "https://neu.example.test/g.xml")
        let follow = setup.wish()
        #expect(await setup.waitForFollowUps(1))

        await setup.coordinator.requestReconcile(playlists: [])

        #expect(await old.value == nil)
        guard case .updated? = await follow.value else {
            Issue.record("der Folgeabruf wurde mit dem alten Lauf verworfen")
            return
        }
        #expect(await setup.idle())
        #expect(setup.hosts == ["alt.example.test", "neu.example.test"])
    }

    @Test func aReconcileBeforeTheFollowUpWishRevokesAndTheWishWaits() async throws {
        // Der Abgleich kommt zuerst: Der alte Lauf steht auf `revoked`, hält aber noch (Abbruch ignoriert).
        let setup = try await HandoverSetup(ignoringCancellation: true)
        let old = await setup.startOld()
        try await setup.world.device.repository.setAddress(entryID: setup.id, address: "https://neu.example.test/g.xml")
        await setup.coordinator.requestReconcile(playlists: [])
        let (coordinator, target) = (setup.coordinator, setup.target)
        #expect(await coordinatorWaitUntil { await coordinator.jobStage(for: target) == .revoked })

        let follow = setup.wish()
        #expect(await setup.waitForFollowUps(1), "ein Wunsch an einen widerrufenen Lauf wartet als Folgeauftrag")
        #expect(await coordinator.wishCount(for: target) == 1)
        setup.latch.openUp()

        _ = await old.value
        guard case .updated? = await follow.value else {
            Issue.record("der Folgeauftrag ging mit dem widerrufenen Lauf verloren")
            return
        }
        #expect(await setup.idle())
    }

    // MARK: - K-2: Rückzug des letzten Wunschs einer Automatik

    @Test func aFollowUpSurvivesTheWithdrawalOfAnAutomaticRun() async throws {
        let setup = try await HandoverSetup()
        let (coordinator, now) = (setup.coordinator, CoordinatorWorld.now)
        let automatic = Task { await coordinator.runAutomaticPass(activePlaylist: nil, network: .unmetered, now: now) }
        #expect(await coordinatorAwaitRunning(coordinator, setup.target))
        #expect(await setup.waitAdmitted())
        // Wie `startOld`: Erst wenn der alte Abruf begonnen hat, ist „alt“ in den Abrufen sicher (B-986).
        #expect(await setup.waitOldDownloadStarted())
        try await setup.changeAddress(to: "neu.example.test")
        let follow = setup.wish()
        #expect(await setup.waitForFollowUps(1))

        automatic.cancel()

        guard case .updated? = await follow.value else {
            Issue.record("der Rückzug der Automatik riss den Folgeauftrag mit")
            return
        }
        _ = await automatic.value
        #expect(await setup.idle())
        #expect(setup.hosts == ["alt.example.test", "neu.example.test"])
    }

    // MARK: - K-3: ein Wunsch nach „Abbrechen“

    @Test func aSyncRightAfterCancelGetsAFreshRun() async throws {
        let setup = try await HandoverSetup(ignoringCancellation: true)
        let old = await setup.startOld()
        await setup.coordinator.cancel(setup.target)
        let (coordinator, target) = (setup.coordinator, setup.target)
        #expect(await coordinator.jobStage(for: target) == .revoked)

        let follow = setup.wish()
        #expect(await setup.waitForFollowUps(1), "der sterbende Lauf nimmt keinen Wunsch mehr an")
        setup.latch.openUp()

        _ = await old.value
        guard case .updated? = await follow.value else {
            Issue.record("der Wunsch schloss sich einem sterbenden Lauf an und bekam nil")
            return
        }
        #expect(await setup.idle())
        #expect(setup.hosts == ["alt.example.test", "alt.example.test"], "ein frischer Lauf")
    }

    // MARK: - AK-2: eindeutige Übergabe

    @Test func aRepeatedCancelNeverRemovesARevokedRunningJob() async throws {
        let setup = try await HandoverSetup(ignoringCancellation: true)
        let old = await setup.startOld()
        let (coordinator, target) = (setup.coordinator, setup.target)

        await coordinator.cancel(target)
        await coordinator.cancel(target)
        await coordinator.cancelAll()

        #expect(await coordinator.jobStage(for: target) == .revoked, "ein laufender Lauf bleibt bis zu seinem Ende")
        #expect(await coordinator.queueSnapshot().running == target)
        setup.latch.openUp()
        _ = await old.value
        #expect(await setup.idle())
        #expect(await coordinator.jobStage(for: target) == nil)
    }

    @Test func oneWithdrawnOfTwoFollowUpsLeavesTheOtherExactlyOnce() async throws {
        let setup = try await HandoverSetup()
        let old = await setup.startOld()
        try await setup.changeAddress(to: "neu.example.test")
        let first = setup.wish()
        let second = setup.wish()
        #expect(await setup.waitForFollowUps(2))

        first.cancel()
        #expect(await first.value == nil)
        #expect(await setup.waitForFollowUps(1))
        setup.latch.openUp()

        _ = await old.value
        guard case .updated? = await second.value else {
            Issue.record("der verbliebene Folgeauftrag lief nicht")
            return
        }
        #expect(await setup.idle())
        #expect(setup.hosts == ["alt.example.test", "neu.example.test"])
        #expect(await setup.coordinator.followUpCount(for: setup.target) == 0)
    }

    @Test func aRefusedFollowUpIsAnsweredOnceAndTheRestStillRuns() async throws {
        // Zwei Folgeaufträge, einer mit eigener Reset-Sperre, die inzwischen einen Reset durchlief: nur dieser endet mit nil.
        let setup = try await HandoverSetup()
        let old = await setup.startOld()
        try await setup.changeAddress(to: "neu.example.test")
        let own = ActivityQuiesce()
        let (coordinator, target) = (setup.coordinator, setup.target)
        let refused = Task { await ActivityQuiesce.$current.withValue(own) { await coordinator.syncNow(target) } }
        let kept = setup.wish()
        #expect(await setup.waitForFollowUps(2))
        own.engage()
        own.release()
        setup.latch.openUp()

        _ = await old.value
        #expect(await refused.value == nil, "der Wunsch mit überholter Reset-Epoche endet mit nil")
        guard case .updated? = await kept.value else {
            Issue.record("der gültige Folgeauftrag ging mit dem abgewiesenen verloren")
            return
        }
        #expect(await setup.idle())
        #expect(setup.hosts == ["alt.example.test", "neu.example.test"])
    }

    @Test func aConcurrentTargetKeepsItsOwnJobWhileTheHandoverRuns() async throws {
        // Ziel B hat seinen eigenen Lauf; die Übergabe von A ersetzt nur den Eintrag von A.
        let world = try CoordinatorWorld()
        let first = try await world.addExternal(name: "Erste", host: "erste.example.test")
        let second = try await world.addExternal(name: "Zweite", host: "zweite.example.test")
        let latch = CoordinatorLatch()
        let coordinator = world.coordinator(download: world.download(hostLatches: ["erste.example.test": latch]))
        let (firstTarget, secondTarget) = (EPGRefreshTarget.external(entryID: first), EPGRefreshTarget.external(entryID: second))
        let old = Task { await coordinator.syncNow(firstTarget) }
        #expect(await coordinatorAwaitRunning(coordinator, firstTarget))
        #expect(await coordinatorWaitUntil { await coordinator.runningAdmittedOrder() != nil })
        let other = Task { await coordinator.syncNow(secondTarget) }
        #expect(await coordinatorWaitUntil { await coordinator.queueSnapshot().queued == [secondTarget] })
        try await EPGAddressChange(sources: world.device.repository, cache: world.cache)
            .setAddress(entryID: first, address: "https://erste-neu.example.test/g.xml")
        let follow = Task { await coordinator.syncNow(firstTarget) }
        #expect(await coordinatorWaitUntil { await coordinator.followUpCount(for: firstTarget) == 1 })
        #expect(await coordinator.jobStage(for: secondTarget) == .waiting)
        latch.openUp()

        let done = await coordinatorWaitUntil { world.recorder.downloadCount == 3 }
        #expect(done, "alle drei Abrufe laufen")
        if !done {
            other.cancel()
            follow.cancel()
        }
        _ = await old.value
        guard case .updated? = await other.value, case .updated? = await follow.value else {
            Issue.record("ein Ziel verlor seinen Wunsch bei der Übergabe des anderen")
            return
        }
        #expect(world.recorder.downloads.map(\.host).sorted()
                == ["erste-neu.example.test", "erste.example.test", "zweite.example.test"])
        #expect(world.recorder.maxInFlight == 1, "das eine Download-Limit bleibt")
    }
}
