import Foundation
import Testing
import IPTVModels
@testable import IPTVSync

/// B-905 PR 7a, §25 T4: Die Meldung eines lokalen Schreibwegs zählt nur für einen Lauf, dessen
/// Anmeldung **vor** ihr lag. Ein Lauf, der sich danach anmeldet, liest die neue Adresse; ihm schließen sich Wünsche an, auch
/// vorläufige bei der Auflösung. Klasse: Meldung vor/nach Anmeldung × direkter Anschluss/Auflösung × Fassade/Nachzug × zwei Meldungen.
@Suite(.timeLimit(.minutes(3))) struct EPGCoordinatorNoteOrderTests {
    // MARK: - Meldung vor der Anmeldung

    /// Auflösung: Der Wunsch ist vorläufig beigetreten, die Meldung kommt vor der Anmeldung → Beitritt, ein Abruf.
    @Test func aNoteBeforeTheAdmissionKeepsAPendingWishAtTheRun() async throws {
        let setup = try await HandoverSetup()
        let coordinator = setup.coordinator
        let (job, wish) = try await withUnadmittedRun(setup) { job in
            let wish = setup.wish()
            #expect(await coordinatorAwaitWishes(coordinator, setup.target, 2), "vorläufig beigetreten")
            await coordinator.noteLocalAddressChange(setup.target)
            return (job, wish)
        }

        #expect(await setup.waitAdmitted())
        #expect(await coordinator.followUpCount(for: setup.target) == 0, "die Anmeldung ist jünger als die Meldung: Beitritt")
        #expect(await coordinator.wishCount(for: setup.target) == 2)
        setup.latch.openUp()
        guard case .updated? = await job.value, case .updated? = await wish.value else {
            Issue.record("beide Wünsche hätten das Ergebnis des einen Laufs bekommen müssen")
            return
        }
        #expect(await setup.idle())
        #expect(setup.hosts == [HandoverSetup.oldHost], "genau ein Abruf")
    }

    /// Direkter Anschluss: Der Lauf meldet sich nach der Meldung an; ein späterer Wunsch tritt direkt bei.
    @Test func aWishJoinsARunAdmittedAfterTheNoteDirectly() async throws {
        let setup = try await HandoverSetup()
        let coordinator = setup.coordinator
        let job = try await withUnadmittedRun(setup) { job in
            await coordinator.noteLocalAddressChange(setup.target)
            return job
        }
        #expect(await setup.waitAdmitted())

        let wish = setup.wish()

        #expect(await coordinatorAwaitWishes(coordinator, setup.target, 2), "direkter Beitritt")
        #expect(await coordinator.followUpCount(for: setup.target) == 0)
        setup.latch.openUp()
        guard case .updated? = await job.value, case .updated? = await wish.value else {
            Issue.record("beide Wünsche hätten das Ergebnis des einen Laufs bekommen müssen")
            return
        }
        #expect(await setup.idle())
        #expect(setup.hosts == [HandoverSetup.oldHost], "genau ein Abruf")
    }

    /// Zwei Meldungen: Die erste kam vor der Anmeldung, die zweite danach → nur die zweite sperrt; der frühere Beitritt bleibt.
    @Test func aSecondNoteAfterTheAdmissionLocksARunAdmittedBetweenTwoNotes() async throws {
        let setup = try await HandoverSetup()
        let coordinator = setup.coordinator
        let job = try await withUnadmittedRun(setup) { job in
            await coordinator.noteLocalAddressChange(setup.target)
            return job
        }
        #expect(await setup.waitAdmitted())
        let early = setup.wish()
        #expect(await coordinatorAwaitWishes(coordinator, setup.target, 2), "vor der zweiten Meldung beigetreten")

        await coordinator.noteLocalAddressChange(setup.target)
        let late = setup.wish()

        #expect(await setup.waitForFollowUps(1), "nach der zweiten Meldung: Folgeauftrag")
        setup.latch.openUp()
        guard case .updated? = await job.value, case .updated? = await early.value, case .updated? = await late.value else {
            Issue.record("jeder Wunsch hätte genau eine Antwort bekommen müssen")
            return
        }
        #expect(await setup.idle())
        #expect(setup.hosts.count == 2, "der Lauf und genau ein Folgeabruf: \(setup.hosts)")
    }

    // MARK: - Wartendes Ziel: Beitritt nach der Meldung, Start vor Schreibabschluss

    @Test func aWishJoinsAWaitingTargetAfterTheNoteAndItStartsBeforeTheWriteCompletes() async throws {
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

        // Das Tor des zweiten Ziels gehört dem Schreiber: Meldung gesendet, Schreiben läuft noch.
        let wish = try await SourceWriteGate.withExclusiveAccess(sourceID: second, on: .shared) {
            await coordinator.noteLocalAddressChange(secondTarget)
            let wish = Task { await coordinator.syncNow(secondTarget) }
            #expect(await coordinatorAwaitWishes(coordinator, secondTarget, 2), "der wartende Lauf nimmt den Wunsch auf")
            latch.openUp()
            #expect(await coordinatorAwaitRunning(coordinator, secondTarget), "der Lauf startet vor Schreibabschluss")
            #expect(await coordinator.runningAdmittedOrder() == nil)
            return wish
        }

        _ = await running.value
        guard case .updated? = await waiting.value, case .updated? = await wish.value else {
            Issue.record("beide Wünsche hätten das Ergebnis des einen Laufs bekommen müssen")
            return
        }
        #expect(await ctx.waitForIdle())
        #expect(ctx.recorder.downloads.map(\.host) == ["erste.example.test", "zweite.example.test"], "ein Abruf des zweiten Ziels")
    }

    // MARK: - Die echte Fassade, beide Anmeldungsausgänge

    /// (a) Der Lauf meldet sich nach dem Schreiben mit der neuen Adresse an: Der Wunsch der Fassade tritt bei, ein Download.
    @Test func theFacadeChangeBeforeTheAdmissionLetsTheRunCarryTheNewAddress() async throws {
        let ctx = try FormsFixture(appleTV: true)
        let id = try await ctx.addOwn("TV", host: "alt.example.test")
        let target = EPGRefreshTarget.external(entryID: id)
        let coordinator = ctx.coordinator
        let (change, job) = try await SourceWriteGate.withExclusiveAccess(sourceID: id, on: .shared) {
            let change = Task {
                try await ctx.actions.setAddress(
                    entryID: id, address: "https://neu.example.test/g.xml", legacyPlaylist: nil, adoptionName: "",
                    proceed: FormsFixture.allow
                )
            }
            #expect(await waitForGateWaiters(id, 1), "der Schreiber steht als Erster am Tor")
            let job = Task { await coordinator.syncNow(target) }
            #expect(await coordinatorAwaitRunning(coordinator, target))
            #expect(await waitForGateWaiters(id, 2), "der Lauf steht dahinter und ist nicht angemeldet")
            return (change, job)
        }

        try await change.value
        guard case .updated? = await job.value else {
            Issue.record("der Lauf mit der neuen Adresse hätte ein Ergebnis bekommen müssen")
            return
        }
        #expect(await ctx.waitForIdle())
        #expect(await coordinator.followUpCount(for: target) == 0)
        #expect(ctx.recorder.downloads.map(\.host) == ["neu.example.test"], "ein Download, der neuen Adresse")
        #expect(ctx.recorder.maxInFlight == 1)
    }

    /// (b) Der Lauf ist mit der alten Adresse angemeldet, dann kommt die echte Fassadenänderung: Folgeauftrag, ein Abruf der neuen.
    @Test func theFacadeChangeAfterTheAdmissionRunsOneFollowUpWithTheNewAddress() async throws {
        let held = try await HeldTV()

        try await held.change()

        #expect(await coordinatorWaitUntil { await held.coordinator.followUpCount(for: held.target) == 1 })
        held.latch.openUp()
        #expect(await held.old.value == .superseded)
        #expect(await held.idleAndHosts() == [HeldTV.oldHost, "neu.example.test"], "genau ein Abruf der neuen Adresse")
    }
}
