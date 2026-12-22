import Foundation
import Testing
import IPTVModels
@testable import IPTVSync

/// B-905 PR 9, Plan §26.5 (G-1 bis G-21) und §26.14: Der Koordinator mit einem Träger, verdrahtet wie in der App. Der
/// Hintergrund wird über `appPhaseChanged` ausgelöst; das System wird durch `systemDidStart` und `systemDidExpire` gespielt.
@Suite(.timeLimit(.minutes(3))) struct EPGCoordinatorCarriageTests {
    private static let updated = EPGRunResult.updated(count: 2, truncated: false)

    // MARK: - G-1: ohne Träger wie heute

    @Test func withoutACarrierTheBackgroundEndsACarriedFlaggedRunLikeToday() async throws {
        let harness = try await CarriageHarness(accept: false)
        let run = harness.carriedSync(harness.first)
        #expect(await coordinatorAwaitRunning(harness.coordinator, harness.first))

        harness.carrier.appPhaseChanged(isBackground: true)

        #expect(await run.value == nil, "kein Auftrag: Der Abruf endet ohne Wort")
        #expect(await harness.coordinator.status().isEmpty)
        #expect(await harness.idle())
        #expect(harness.log.events.contains("raise:all"), "alles endet, beide Zähler steigen")
    }

    // MARK: - G-2: Hintergrund mit Träger

    @Test func aCarriedHandstartSurvivesTheBackground() async throws {
        let harness = try await CarriageHarness()
        let run = harness.carriedSync(harness.first)
        #expect(await coordinatorAwaitRunning(harness.coordinator, harness.first))
        let id = await harness.attach()

        harness.carrier.appPhaseChanged(isBackground: true)
        #expect(await harness.waitForNotify(.uncarriedRuns))
        #expect(await harness.coordinator.queueSnapshot().running == harness.first, "der getragene Lauf läuft weiter")
        harness.pair.latch.openUp()

        #expect(await run.value == Self.updated)
        #expect(await coordinatorWaitUntil { harness.log.events.contains("complete:\(id ?? ""):true") })
    }

    @Test func aCarriedSyncAllContinuesWithItsRemainingTargets() async throws {
        let harness = try await CarriageHarness()
        let pass = harness.carriedSyncAll()
        #expect(await coordinatorAwaitRunning(harness.coordinator, harness.first))
        await harness.attach()

        harness.carrier.appPhaseChanged(isBackground: true)
        #expect(await harness.waitForNotify(.uncarriedRuns))
        harness.pair.latch.openUp()

        let reports = try #require(await pass.value)
        #expect(reports.map(\.target) == [harness.first, harness.second], "das nächste Ziel wird im Hintergrund zugelassen")
        #expect(reports.map(\.result) == [Self.updated, Self.updated])
    }

    // MARK: - G-3: alles Ungetragene endet

    @Test func carriedBackgroundEndsEverythingUncarried() async throws {
        let harness = try await CarriageHarness()
        let holder = harness.holdLease()
        await harness.attach()
        let coordinator = harness.coordinator
        // Die Automatik läuft über das erste Ziel, ein ungetragener Handstart wartet auf das zweite.
        let pass = Task { await coordinator.runAutomaticPass(activePlaylist: nil, network: .unmetered, now: CoordinatorWorld.now) }
        #expect(await coordinatorAwaitRunning(coordinator, harness.first))
        let manual = Task { await coordinator.syncNow(harness.second) }
        #expect(await coordinatorWaitUntil { await coordinator.queueSnapshot().queued == [harness.second] })

        harness.carrier.appPhaseChanged(isBackground: true)
        #expect(await harness.waitForNotify(.uncarriedRuns))
        harness.pair.latch.openUp()

        let reports = await pass.value
        #expect(reports.count == 1 && reports.first?.result == nil, "die Automatik endet ohne Wort und nimmt kein weiteres Ziel")
        #expect(await manual.value == nil, "der ungetragene Handstart endet")
        // Nur das zweite Ziel zählt: Ob das erste vor dem Abbruch noch bis zum Download kam, hängt vom Zeitpunkt ab.
        #expect(harness.recorder.downloads.filter { $0.host == CoordinatorPair.secondHost }.isEmpty, "das zweite Ziel startet nie")
        #expect(await coordinator.status().isEmpty)
        holder.release.openUp()
        await holder.task.value
    }

    private struct FollowUpWishes {
        let old: Task<EPGRunResult?, Never>
        let carried: Task<EPGRunResult?, Never>?
        let uncarried: Task<EPGRunResult?, Never>?
    }

    /// Zwei Wünsche mit anderer Reset-Sperre werden Folgeaufträge hinter dem laufenden ungetragenen Lauf.
    private func followUps(
        _ harness: CarriageHarness, carriedFollowUp: Bool, uncarriedFollowUp: Bool
    ) async throws -> FollowUpWishes {
        let coordinator = harness.coordinator
        let old = Task { await coordinator.syncNow(harness.first) }
        #expect(await coordinatorAwaitRunning(coordinator, harness.first))
        let gate = ActivityQuiesce()
        let (carrier, first) = (harness.carrier, harness.first)
        var carried: Task<EPGRunResult?, Never>?
        var uncarried: Task<EPGRunResult?, Never>?
        let wanted = (carriedFollowUp ? 1 : 0) + (uncarriedFollowUp ? 1 : 0)
        if carriedFollowUp {
            carried = Task {
                await ActivityQuiesce.$current.withValue(gate) {
                    await carrier.carry {
                        await coordinator.syncNow(first, since: coordinator.admissionEpoch(carried: true), carried: true)
                    } ?? nil
                }
            }
        }
        if uncarriedFollowUp {
            uncarried = Task { await ActivityQuiesce.$current.withValue(gate) { await coordinator.syncNow(first) } }
        }
        #expect(await coordinatorWaitUntil { await coordinator.followUpCount(for: first) == wanted })
        return FollowUpWishes(old: old, carried: carried, uncarried: uncarried)
    }

    @Test func carriedBackgroundDropsOnlyUncarriedFollowUps() async throws {
        let harness = try await CarriageHarness()
        let wishes = try await followUps(harness, carriedFollowUp: true, uncarriedFollowUp: true)
        let (old, carried, uncarried) = (wishes.old, wishes.carried, wishes.uncarried)
        await harness.attach()

        harness.carrier.appPhaseChanged(isBackground: true)
        #expect(await harness.waitForNotify(.uncarriedRuns))
        harness.pair.latch.openUp()

        #expect(await old.value == nil, "der ungetragene Lauf endet")
        #expect(await uncarried?.value == nil, "der ungetragene Folgeauftrag endet ohne Wort")
        #expect(await carried?.value == Self.updated, "der getragene Folgeauftrag läuft weiter")
    }

    @Test func aCarriedFollowUpSurvivesTheHandOverInBackground() async throws {
        let harness = try await CarriageHarness()
        let wishes = try await followUps(harness, carriedFollowUp: true, uncarriedFollowUp: false)
        let (old, carried) = (wishes.old, wishes.carried)
        await harness.attach()

        harness.carrier.appPhaseChanged(isBackground: true)
        #expect(await harness.waitForNotify(.uncarriedRuns))
        #expect(await old.value == nil, "der alte Lauf endet; die Übergabe gründet den Nachfolger")
        harness.pair.latch.openUp()

        #expect(await carried?.value == Self.updated, "der Nachfolger läuft im Hintergrund unter dem Träger")
        #expect(await harness.idle())
    }

    // MARK: - G-12: ein Platz

    @Test func carriedRunsStillShareOneDownloadSlot() async throws {
        let harness = try await CarriageHarness()
        let pass = harness.carriedSyncAll()
        let single = harness.carriedSync(harness.second)
        #expect(await coordinatorAwaitRunning(harness.coordinator, harness.first))
        await harness.attach()
        harness.carrier.appPhaseChanged(isBackground: true)
        #expect(await harness.waitForNotify(.uncarriedRuns))

        harness.pair.latch.openUp()
        _ = await pass.value
        _ = await single.value

        #expect(harness.recorder.maxInFlight == 1, "nie zwei Downloads zugleich, auch im Hintergrund")
    }

    // MARK: - G-13: Automatik

    @Test func anAutomaticRequestIsNeverCarried() async throws {
        let harness = try await CarriageHarness()
        let holder = harness.holdLease()
        await harness.attach()
        let coordinator = harness.coordinator
        let pass = Task { await coordinator.runAutomaticPass(activePlaylist: nil, network: .unmetered, now: CoordinatorWorld.now) }
        #expect(await coordinatorAwaitRunning(coordinator, harness.first))

        #expect(await coordinator.isCarriedForTest(harness.first) == false, "die Automatik meldet nie einen Auftrag an")
        harness.carrier.appPhaseChanged(isBackground: true)
        #expect(await harness.waitForNotify(.uncarriedRuns))
        harness.pair.latch.openUp()

        #expect(await pass.value.first?.result == nil, "auch mit Träger endet die Automatik im Hintergrund")
        holder.release.openUp()
        await holder.task.value
    }

    // MARK: - G-17: Beitritt in beiden Reihenfolgen

    @Test(arguments: [true, false])
    func aCarriedWishMakesAJoinedRunCarried(carriedFirst: Bool) async throws {
        let harness = try await CarriageHarness()
        let coordinator = harness.coordinator
        let (first, carrier) = (harness.first, harness.carrier)
        let uncarried: @Sendable () -> Task<EPGRunResult?, Never> = { Task { await coordinator.syncNow(first) } }
        let carried: Task<EPGRunResult?, Never>
        let plain: Task<EPGRunResult?, Never>
        if carriedFirst {
            carried = harness.carriedSync(first)
            #expect(await coordinatorAwaitRunning(coordinator, first))
            plain = uncarried()
        } else {
            plain = uncarried()
            #expect(await coordinatorAwaitRunning(coordinator, first))
            #expect(await coordinatorWaitUntil { await coordinator.runningAdmittedOrder() != nil })
            carried = harness.carriedSync(first)
        }
        #expect(await coordinatorAwaitWishes(coordinator, first, 2))
        #expect(await coordinator.isCarriedForTest(first) == true, "ein getragener Wunsch macht den Lauf getragen")
        await harness.attach()

        carrier.appPhaseChanged(isBackground: true)
        #expect(await harness.waitForNotify(.uncarriedRuns))
        harness.pair.latch.openUp()

        #expect(await carried.value == Self.updated, "der Lauf überlebt den Hintergrund")
        #expect(await plain.value == Self.updated, "auch der ungetragene Wunsch bekommt sein Ergebnis")
    }
}
