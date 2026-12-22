import Foundation
import SwiftData
import Testing
import IPTVModels
@testable import IPTVSync

/// Ein Apple TV mit einer eigenen Quelle, deren Abruf der alten Adresse angemeldet am Riegel hält.
struct HeldTV {
    static let oldHost = "alt.example.test"
    static let newAddress = "https://neu.example.test/g.xml"
    let ctx: FormsFixture
    let id: UUID
    let latch = CoordinatorLatch()
    let target: EPGRefreshTarget
    let old: Task<EPGRunResult?, Never>
    var coordinator: EPGRefreshCoordinator { ctx.coordinator }

    init(quiesce: ActivityQuiesce? = nil) async throws {
        let latch = latch
        ctx = try FormsFixture(latch: latch, latchedHost: HeldTV.oldHost, appleTV: true)
        id = try await ctx.addOwn("TV", host: HeldTV.oldHost)
        target = .external(entryID: id)
        let (coordinator, target) = (ctx.coordinator, target)
        old = Self.inScope(quiesce) { Task { await coordinator.syncNow(target) } }
        #expect(await coordinatorAwaitRunning(coordinator, target))
        #expect(await coordinatorWaitUntil { await coordinator.runningAdmittedOrder() != nil })
        #expect(await ctx.waitForDownloads(1))
    }

    /// Läuft `body` unter der Reset-Sperre `quiesce` (falls gegeben): Tasks, die es anlegt, erben sie.
    static func inScope<T>(_ quiesce: ActivityQuiesce?, _ body: () -> T) -> T {
        guard let quiesce else { return body() }
        return ActivityQuiesce.$current.withValue(quiesce, operation: body)
    }

    /// Der Wechsel über die echte Fassade; ihr Folgeabruf entsteht erst nach dem Festschreiben.
    func change(proceed: @escaping SourceWriteProceed = FormsFixture.allow) async throws {
        try await ctx.actions.setAddress(
            entryID: id, address: HeldTV.newAddress, legacyPlaylist: nil, adoptionName: "",
            proceed: proceed
        )
    }

    func idleAndHosts() async -> [String] {
        _ = await ctx.waitForIdle()
        return ctx.recorder.downloads.map(\.host)
    }
}

/// B-905 PR 7a, Plan §25 T4 (Klasse K, B-3), Nutzerentscheid „Anschluss ohne Nachlesen“: Auf Apple TV bleibt die Fassung beim
/// lokalen Überschreiben gleich. Jeder lokale Schreibweg meldet dem Koordinator **vor dem Schreiben** (`noteLocalAddressChange`,
/// unter dem Tor der Quelle). Ab dann wird jeder neue und jeder vorläufige Wunsch für dieses Ziel zum Folgeauftrag; wer vorher
/// beitrat, behält das Ergebnis seines Laufs. Ohne lokalen Schreibweg (iPhone, iPad) gibt es keine Meldung.
@Suite(.timeLimit(.minutes(3))) struct EPGCoordinatorAttemptTests {
    private static let newAddress = "https://neu.example.test/g.xml"
    private static let oldHost = "alt.example.test"

    // MARK: - Meldung vor dem Wunsch, angemeldeter Lauf (P-03)

    @Test func aLocalOverwriteDuringARunFetchesTheNewAddressOnce() async throws {
        let held = try await HeldTV()

        try await held.change()

        #expect(await coordinatorWaitUntil { await held.coordinator.followUpCount(for: held.target) == 1 },
                "die Meldung kam vor dem Wunsch der Fassade: Folgeauftrag")
        held.latch.openUp()
        #expect(await held.old.value == .superseded, "der alte Lauf endet überholt")
        #expect(await held.idleAndHosts() == [Self.oldHost, "neu.example.test"], "genau ein Abruf der neuen Adresse")
        #expect(await held.coordinator.followUpCount(for: held.target) == 0)
        #expect(held.ctx.recorder.maxInFlight == 1, "höchstens ein Download zugleich")
    }

    // MARK: - Wunsch vor der Meldung: er behält das Ergebnis seines Laufs

    @Test func aWishBeforeTheNoteKeepsTheResultOfItsRun() async throws {
        let held = try await HeldTV()
        let (coordinator, target) = (held.coordinator, held.target)
        let early = Task { await coordinator.syncNow(target) }
        #expect(await coordinatorAwaitWishes(coordinator, target, 2), "der Wunsch trat dem angemeldeten Lauf bei")

        try await held.change()

        #expect(await coordinatorWaitUntil { await coordinator.followUpCount(for: target) == 1 }, "nur der Wunsch der Fassade folgt")
        held.latch.openUp()
        #expect(await early.value == .superseded, "ehrlich: Er kam vor der Änderung und bekommt das Ergebnis seines Laufs")
        #expect(await held.old.value == .superseded)
        #expect(await held.idleAndHosts() == [Self.oldHost, "neu.example.test"])
    }

    // MARK: - Zwei Wünsche, ein Rückzug

    @Test func twoWishesWithOneWithdrawalAnswerEachWishOnceAndFetchOnce() async throws {
        let held = try await HeldTV()
        try await EPGAddressChange(sources: held.ctx.repository, cache: held.ctx.world.cache).noting(held.coordinator)
            .saveLocalAddress(entryID: held.id, address: HeldTV.newAddress)
        let (coordinator, target) = (held.coordinator, held.target)
        let first = Task { await coordinator.syncNow(target) }
        let second = Task { await coordinator.syncNow(target) }
        #expect(await coordinatorWaitUntil { await coordinator.followUpCount(for: target) == 2 })

        first.cancel()

        #expect(await first.value == nil, "der zurückgezogene Wunsch endet ohne Ergebnis, genau einmal")
        #expect(await coordinatorWaitUntil { await coordinator.followUpCount(for: target) == 1 })
        held.latch.openUp()
        guard case .updated? = await second.value else {
            Issue.record("der verbleibende Wunsch bekam kein Ergebnis der neuen Adresse")
            return
        }
        _ = await held.old.value
        #expect(await held.idleAndHosts() == [Self.oldHost, "neu.example.test"])
    }

    // MARK: - Meldung bei wartendem Job

    @Test func aWaitingTargetThatChangedItsAddressLocallyRunsOnceWithTheNewAddress() async throws {
        let latch = CoordinatorLatch()
        let ctx = try FormsFixture(latch: latch, latchedHost: "erste.example.test", appleTV: true)
        let first = try await ctx.addOwn("Erste", host: "erste.example.test")
        let second = try await ctx.addOwn("Zweite", host: "zweite.example.test")
        let (firstTarget, secondTarget) = (EPGRefreshTarget.external(entryID: first), EPGRefreshTarget.external(entryID: second))
        let coordinator = ctx.coordinator
        let running = Task { await coordinator.syncNow(firstTarget) }
        #expect(await coordinatorAwaitRunning(coordinator, firstTarget))
        let waiting = Task { await coordinator.syncNow(secondTarget) }
        #expect(await coordinatorWaitUntil { await coordinator.queueSnapshot().queued == [secondTarget] })

        try await ctx.actions.setAddress(
            entryID: second, address: Self.newAddress, legacyPlaylist: nil, adoptionName: "", proceed: FormsFixture.allow
        )
        #expect(await coordinatorWaitUntil { await coordinator.wishCount(for: secondTarget) == 2 },
                "ein wartender Lauf liest erst beim Start: Der Wunsch tritt bei")
        #expect(await coordinator.followUpCount(for: secondTarget) == 0)
        latch.openUp()

        _ = await running.value
        guard case .updated? = await waiting.value else {
            Issue.record("der wartende Lauf bekam kein Ergebnis")
            return
        }
        #expect(await ctx.waitForIdle())
        #expect(ctx.recorder.downloads.map(\.host) == ["erste.example.test", "neu.example.test"], "ein Abruf der neuen Adresse")
        #expect(ctx.recorder.maxInFlight == 1)
    }

    // MARK: - Meldung bei widerrufenem Lauf, zwei Meldungen hintereinander

    @Test func aNoteOnARevokedRunLeavesTheWishAFollowUp() async throws {
        let setup = try await HandoverSetup(ignoringCancellation: true)
        let old = await setup.startOld()
        await setup.coordinator.revokeRunningRun()
        #expect(await setup.coordinator.jobStage(for: setup.target) == .revoked)

        await setup.coordinator.noteLocalAddressChange(setup.target)
        let wish = setup.wish()

        #expect(await setup.waitForFollowUps(1))
        setup.latch.openUp()
        _ = await old.value
        guard case .updated? = await wish.value else {
            Issue.record("der Wunsch bekam kein Ergebnis")
            return
        }
        #expect(await setup.idle())
    }

    @Test func twoNotesInARowLeaveOneFollowUpFetch() async throws {
        let setup = try await HandoverSetup()
        let old = await setup.startOld()
        await setup.coordinator.noteLocalAddressChange(setup.target)
        await setup.coordinator.noteLocalAddressChange(setup.target)
        let wish = setup.wish()
        #expect(await setup.waitForFollowUps(1))

        setup.latch.openUp()
        _ = await old.value
        guard case .updated? = await wish.value else {
            Issue.record("der Wunsch bekam kein Ergebnis")
            return
        }
        #expect(await setup.idle())
        #expect(setup.hosts.count == 2)
    }

    // MARK: - Abgewiesenes Schreiben nach der Meldung

    @Test func aRefusedWriteAfterTheNoteCostsAtMostOneNeedlessFollowUp() async throws {
        let held = try await HeldTV()
        let checks = FirstCheckOnly()
        await #expect(throws: EPGSourceActionError.parentalLocked) { try await held.change(proceed: { checks.next() }) }
        let (coordinator, target) = (held.coordinator, held.target)
        let wish = Task { await coordinator.syncNow(target) }

        #expect(await coordinatorWaitUntil { await coordinator.followUpCount(for: target) == 1 },
                "die Meldung ging vor der Abweisung hinaus: Der Wunsch folgt")
        held.latch.openUp()
        guard case .updated? = await held.old.value, case .updated? = await wish.value else {
            Issue.record("beide Wünsche hätten ein Ergebnis bekommen müssen")
            return
        }
        #expect(await held.idleAndHosts() == [Self.oldHost, Self.oldHost], "höchstens ein überflüssiger Abruf, nie ein falscher")
        #expect(try await held.ctx.repository.address(entryID: held.id)?.contains("alt.example.test") == true, "nichts geschrieben")
    }

    // MARK: - Abbrechen, Hintergrund, Reset nach der Meldung

    @Test func aCancelAfterTheNoteEndsTheFollowUp() async throws {
        let held = try await HeldTV()
        try await held.change()
        #expect(await coordinatorWaitUntil { await held.coordinator.followUpCount(for: held.target) == 1 })

        await held.coordinator.cancel(held.target)
        held.latch.openUp()

        #expect(await held.idleAndHosts() == [Self.oldHost], "nach „Abbrechen“ startet kein Abruf mehr")
        #expect(await held.coordinator.followUpCount(for: held.target) == 0)
    }

    @Test func theBackgroundEndsADeferredWishAndStartsNoFetch() async throws {
        let held = try await HeldTV()
        try await held.change()
        #expect(await coordinatorWaitUntil { await held.coordinator.followUpCount(for: held.target) == 1 })

        await held.coordinator.appDidEnterBackground()
        held.latch.openUp()

        _ = await held.old.value
        #expect(await held.ctx.waitForIdle())
        #expect(await held.coordinator.followUpCount(for: held.target) == 0, "der Folgeauftrag endete mit dem Hintergrund")
        #expect(held.ctx.recorder.downloads.map(\.host) == [Self.oldHost], "nach dem Hintergrund startet kein Abruf")
    }

    @Test func aResetAfterTheNoteAnswersTheDeferredWishWithoutAFetch() async throws {
        let quiesce = ActivityQuiesce()
        let held = try await HeldTV(quiesce: quiesce)
        let (coordinator, target) = (held.coordinator, held.target)
        await coordinator.noteLocalAddressChange(target)
        let wish = HeldTV.inScope(quiesce) { Task { await coordinator.syncNow(target) } }
        #expect(await coordinatorWaitUntil { await coordinator.followUpCount(for: target) == 1 })

        quiesce.engage()
        quiesce.release()
        held.latch.openUp()

        #expect(await held.old.value == nil, "ein Reset verwirft das Ergebnis des Laufs")
        #expect(await wish.value == nil, "und beantwortet den Folgeauftrag ohne Abruf")
        #expect(await held.idleAndHosts() == [Self.oldHost])
        #expect(await coordinator.followUpCount(for: target) == 0)
    }

    // MARK: - P-11: iPhone und iPad ohne Meldung, bisheriger Beitritt

    @Test func withoutALocalWriteAWishAtTheSameVersionJoinsTheAdmittedRun() async throws {
        let setup = try await HandoverSetup()
        let old = await setup.startOld()

        let wish = setup.wish()

        #expect(await coordinatorAwaitWishes(setup.coordinator, setup.target, 2), "direkter Anschluss")
        #expect(await setup.coordinator.followUpCount(for: setup.target) == 0)
        setup.latch.openUp()
        guard case .updated? = await old.value, case .updated? = await wish.value else {
            Issue.record("beide Wünsche hätten das Ergebnis des einen Laufs bekommen müssen")
            return
        }
        #expect(await setup.idle())
        #expect(setup.hosts == [HandoverSetup.oldHost], "ein Abruf, kein zweiter")
    }

    @Test func withoutALocalWriteAPendingWishResolvesToAJoinAtThePublication() async throws {
        let setup = try await HandoverSetup()
        let coordinator = setup.coordinator
        let (job, wish) = try await withUnadmittedRun(setup) { job in
            let wish = setup.wish()
            #expect(await coordinatorAwaitWishes(coordinator, setup.target, 2), "vorläufig beigetreten")
            return (job, wish)
        }

        #expect(await setup.waitAdmitted())
        #expect(await coordinator.followUpCount(for: setup.target) == 0, "die Auflösung hält den Beitritt")
        #expect(await coordinator.wishCount(for: setup.target) == 2)
        setup.latch.openUp()
        guard case .updated? = await job.value, case .updated? = await wish.value else {
            Issue.record("beide Wünsche hätten das Ergebnis des einen Laufs bekommen müssen")
            return
        }
        #expect(await setup.idle())
        #expect(setup.hosts == [HandoverSetup.oldHost], "ein Abruf, kein zweiter")
    }
}

extension EPGAddressChange {
    /// Eine Änderung, die wie die Fassade an den Koordinator meldet.
    func noting(_ coordinator: EPGRefreshCoordinator) -> EPGAddressChange {
        var change = self
        change.localChangeNote = { await coordinator.noteLocalAddressChange(.external(entryID: $0)) }
        return change
    }
}

/// Wartet (mit Frist), bis mindestens `count` Aufrufer am Tor dieser Quelle warten.
func waitForGateWaiters(_ id: UUID, _ count: Int) async -> Bool {
    await coordinatorWaitUntil { await SourceWriteGate.shared.state(sourceID: id).waiting >= count }
}

/// Das Tor der Quelle gehört dem Test: Der Lauf läuft, meldet sich aber nicht an.
func withUnadmittedRun<T>(
    _ setup: HandoverSetup, _ body: (Task<EPGRunResult?, Never>) async throws -> T
) async throws -> T {
    try await SourceWriteGate.withExclusiveAccess(sourceID: setup.id, on: .shared) {
        let job = Task { await setup.coordinator.syncNow(setup.target) }
        #expect(await coordinatorAwaitRunning(setup.coordinator, setup.target))
        #expect(await setup.coordinator.runningAdmittedOrder() == nil)
        return try await body(job)
    }
}
