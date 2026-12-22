import Foundation
import Testing
import IPTVModels
@testable import IPTVSync

/// B-905 PR 9, Plan §26.14: Die Epoche der Art (AO9-1) und der vorläufige getragene Wunsch (AO9-2, G-20).
@Suite(.timeLimit(.minutes(3))) struct EPGCoordinatorCarriageWishTests {
    /// AO9-1: Die Fassade merkt sich die Epoche der Art. Nach einem Hintergrund mit Träger (nur der Hintergrund-Zähler steigt)
    /// und einem ohne (beide steigen) laufen die Zähler auseinander; ein getragener Knopfdruck liest den Träger-Zähler.
    @Test func aSecondCarriedSyncAfterACarriedBackgroundIsAdmitted() async throws {
        let ctx = try FormsFixture()
        let id = try await ctx.addOwn("Q", host: "epg.example.test")
        await ctx.coordinator.appDidEnterBackground(ending: .uncarriedRuns)
        await ctx.coordinator.appDidEnterBackground(ending: .allRuns)
        #expect(ctx.coordinator.backgroundEpoch != ctx.coordinator.admissionEpoch(carried: true), "die Zähler sind auseinandergelaufen")

        let result = try await ctx.actions.syncNow(.external(entryID: id), carried: true, proceed: FormsFixture.allow)

        #expect(result == .updated(count: 2, truncated: false), "der getragene Aufrufer liest den Zähler seiner Art")
    }

    @Test func anUncarriedSyncStillUsesTheUncarriedEpoch() async throws {
        let ctx = try FormsFixture()
        let id = try await ctx.addOwn("Q", host: "epg.example.test")
        await ctx.coordinator.appDidEnterBackground(ending: .uncarriedRuns)
        await ctx.coordinator.appDidEnterBackground(ending: .allRuns)

        let result = try await ctx.actions.syncNow(.external(entryID: id), proceed: FormsFixture.allow)

        #expect(result == .updated(count: 2, truncated: false))
    }

    /// AO9-2 (Klasse K, G-20): Ein vorläufiger getragener Wunsch an einem nicht getragenen Lauf geht im getragenen Hintergrund
    /// nicht verloren; die Übergabe gründet den Nachfolger. Der ungetragene Wunsch des Laufs endet.
    @Test func aCarriedPendingWishOnAnUncarriedRunSurvivesTheCarriedBackground() async throws {
        let setup = try await HandoverSetup()
        let coordinator = setup.coordinator
        let (old, carried) = try await withUnadmittedRun(setup) { job in
            let carried = Task {
                await coordinator.syncNow(
                    setup.target, since: coordinator.admissionEpoch(carried: true), carried: true
                )
            }
            #expect(await coordinatorAwaitWishes(coordinator, setup.target, 2), "vorläufig beigetreten")
            await coordinator.appDidEnterBackground(ending: .uncarriedRuns)
            return (job, carried)
        }
        setup.latch.openUp()

        #expect(await old.value == nil, "der ungetragene Wunsch endet mit seinem Lauf")
        #expect(await carried.value == .updated(count: 2, truncated: false), "der getragene Wunsch läuft über den Nachfolger weiter")
        #expect(await setup.idle())
    }

    /// Dasselbe ohne Träger: Der getragene Wunsch endet wie jeder andere (E-3).
    @Test func aCarriedPendingWishEndsWithoutACarrier() async throws {
        let setup = try await HandoverSetup()
        let coordinator = setup.coordinator
        let (old, carried) = try await withUnadmittedRun(setup) { job in
            let carried = Task {
                await coordinator.syncNow(
                    setup.target, since: coordinator.admissionEpoch(carried: true), carried: true
                )
            }
            #expect(await coordinatorAwaitWishes(coordinator, setup.target, 2))
            await coordinator.appDidEnterBackground(ending: .allRuns)
            return (job, carried)
        }
        setup.latch.openUp()

        #expect(await old.value == nil)
        #expect(await carried.value == nil)
        #expect(await setup.idle())
    }
}
