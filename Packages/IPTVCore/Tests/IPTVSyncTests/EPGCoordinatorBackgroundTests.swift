import Foundation
import Testing
import IPTVModels
@testable import IPTVSync

/// B-905 PR 6b, Plan §24.15 A-2: Der Hintergrund beendet den **ganzen** Handdurchlauf — nicht nur das laufende Ziel —,
/// und ein Folgeabruf, der vor dem Hintergrund ausgelöst wurde, startet danach nicht mehr.
@Suite(.timeLimit(.minutes(3))) struct EPGCoordinatorBackgroundTests {
    @Test func backgroundStopsTheRemainingTargetsOfSyncAll() async throws {
        let pair = try await CoordinatorPair()
        let coordinator = pair.coordinator()
        let first = EPGRefreshTarget.external(entryID: pair.first)
        let pass = Task { try await coordinator.syncAllNow(activePlaylist: nil) }
        #expect(await coordinatorAwaitRunning(coordinator, first), "das erste Ziel läuft, das zweite wartet auf seine Zulassung")

        await coordinator.appDidEnterBackground()

        let reports = try await pass.value
        #expect(reports.map(\.target) == [first], "der Durchlauf endet mit dem laufenden Ziel")
        #expect(reports.first?.result == nil, "abgebrochen, kein Ergebnis")
        #expect(pair.world.recorder.downloads.filter { $0.host == CoordinatorPair.secondHost }.isEmpty, "das zweite Ziel startet nie")
        #expect(await coordinator.queueSnapshot().running == nil)
        #expect(await coordinator.status().isEmpty, "kein Wort, kein Fehlerstatus")
    }

    @Test func aFollowUpSyncAfterBackgroundNeverStarts() async throws {
        let pair = try await CoordinatorPair()
        let coordinator = pair.world.coordinator(download: pair.world.download())
        let target = EPGRefreshTarget.external(entryID: pair.second)
        // Die Handlung wurde ausgelöst (Epoche gemerkt), dann ging die App in den Hintergrund, dann trifft der Folgeabruf ein.
        let triggered = coordinator.backgroundEpoch
        await coordinator.appDidEnterBackground()

        let late = await coordinator.syncNow(target, since: triggered)

        #expect(late == nil, "kein Lauf nach dem Hintergrund")
        #expect(pair.world.recorder.downloadCount == 0)
        #expect(await coordinator.status()[target] == nil)
        // Eine neue Handlung danach (Vordergrund) startet wie immer.
        let fresh = await coordinator.syncNow(target)
        #expect(fresh == .updated(count: 2, truncated: false))
    }

    @Test func aPassTriggeredBeforeBackgroundDoesNotRunAfterIt() async throws {
        let pair = try await CoordinatorPair()
        let coordinator = pair.world.coordinator(download: pair.world.download())
        let triggered = coordinator.backgroundEpoch
        await coordinator.appDidEnterBackground()

        let reports = try await coordinator.syncAllNow(activePlaylist: nil, since: triggered)

        #expect(reports.isEmpty)
        #expect(pair.world.recorder.downloadCount == 0)
    }
}
