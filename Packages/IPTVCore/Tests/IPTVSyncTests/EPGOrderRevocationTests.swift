import Foundation
import SwiftData
import Testing
import IPTVModels
@testable import IPTVSync

/// B-905 PR 5c, E-2 (b) (Plan §23.11, §23.12): Hat der Abgleich den Widerruf eines laufenden Abrufs **beobachtet**,
/// bleibt der alte Auftrag ungültig, auch wenn die Lage zurückkehrt (`an → aus → an`, `5 → 6 → 5`) — und ein
/// inzwischen angemeldeter neuerer Auftrag bleibt gültig.
///
/// Die Tests lassen den Abruf **nicht abbrechen** (`cancelling: false`) und halten ihn an einem Riegel, der einen
/// Abbruch ignoriert: Sie bilden damit das Fenster nach, in dem der Abbruch zu spät kommt (zwischen Abbruchprüfung
/// und Toreintritt). Dann trägt allein die ersetzte Kennung.
@Suite struct EPGOrderRevocationTests {
    enum Scenario: String, CaseIterable, Sendable, CustomTestStringConvertible {
        case switchedOffAndOn = "an → aus → an"
        case fifthToSixthToFifth = "5 → 6 → 5"
        var testDescription: String { rawValue }
    }

    enum Outcome: String, CaseIterable, Sendable, CustomTestStringConvertible {
        case success = "Erfolg"
        case failure = "Fehler"
        var testDescription: String { rawValue }
    }

    private struct Rig {
        let world: CoordinatorWorld
        let entry: UUID
        let latch = CoordinatorLatch()
        let intruder = UUID()

        /// Fünf wirksame Quellen; `entry` ist die fünfte.
        init() async throws {
            world = try CoordinatorWorld()
            var last = UUID()
            for index in 0..<5 { last = try await world.addExternal(name: "Q\(index)", host: "q\(index).example.test") }
            entry = last
        }

        func coordinator(outcome: Outcome) -> EPGRefreshCoordinator {
            let latch = latch
            return world.coordinator(download: { _, _, _ in
                await latch.waitIgnoringCancellation()
                if outcome == .failure { throw TransportFailure() }
                return try EPGExternalFixtures.downloaded(EPGExternalFixtures.xmltv(count: 2, titlePrefix: "Extern"))
            })
        }

        func revoke(_ scenario: Scenario) async throws {
            switch scenario {
            case .switchedOffAndOn: try await world.device.repository.setEnabled(entryID: entry, enabled: false)
            case .fifthToSixthToFifth:
                try await world.device.deliver([epgRow(.create, intruder, at: 500, name: "Eindringling", version: UUID(), flag: true, index: -1)])
            }
        }

        func restore(_ scenario: Scenario) async throws {
            switch scenario {
            case .switchedOffAndOn: try await world.device.repository.setEnabled(entryID: entry, enabled: true)
            case .fifthToSixthToFifth:
                try await world.device.deliver([epgRow(.delete, intruder, counter: 1, at: 501)])
            }
        }

        func isEffective() async throws -> Bool {
            try await world.device.repository.settings().entry(entry)?.isEffective == true
        }
    }

    private func startRun(
        _ rig: Rig, _ coordinator: EPGRefreshCoordinator
    ) async throws -> (task: Task<EPGRunResult?, Never>, order: EPGAdmittedOrderBox.Order) {
        let entry = rig.entry
        let task = Task { await coordinator.syncNow(.external(entryID: entry)) }
        #expect(await coordinatorAwaitRunning(coordinator, .external(entryID: entry)))
        #expect(await coordinatorWaitUntil { await coordinator.runningAdmittedOrder() != nil })
        return (task, try #require(await coordinator.runningAdmittedOrder()))
    }

    @Test(arguments: Scenario.allCases, Outcome.allCases)
    func theObservedRevocationKeepsTheOldOrderInvalid(scenario: Scenario, outcome: Outcome) async throws {
        let rig = try await Rig()
        let coordinator = rig.coordinator(outcome: outcome)
        let (task, _) = try await startRun(rig, coordinator)

        try await rig.revoke(scenario)
        #expect(try await !rig.isEffective(), "der Widerruf ist wirksam")
        await coordinator.revokeRunningRun(cancelling: false)
        try await rig.restore(scenario)
        #expect(try await rig.isEffective(), "die Lage ist zurückgekehrt: gleiche Kennung, gleiche Adressfassung")
        rig.latch.openUp()

        #expect(await task.value == .superseded, "der alte Auftrag gilt nicht wieder")
        #expect(try rig.world.device.programmeRows(rig.entry) == 0)
        #expect(try rig.world.attempt(of: rig.entry).word == nil, "auch kein Fehlerwort")
    }

    @Test(arguments: Scenario.allCases, Outcome.allCases)
    func withoutTheObservationTheReturnedStateWouldAcceptTheOldOrder(scenario: Scenario, outcome: Outcome) async throws {
        // Die Gegenprobe zum Fehlerbild: ohne beobachteten Widerruf gilt der alte Auftrag wieder.
        let rig = try await Rig()
        let coordinator = rig.coordinator(outcome: outcome)
        let (task, _) = try await startRun(rig, coordinator)

        try await rig.revoke(scenario)
        try await rig.restore(scenario)
        rig.latch.openUp()

        let expected: EPGRunResult = outcome == .success ? .updated(count: 2, truncated: false) : .failed(.download)
        #expect(await task.value == expected)
    }

    @Test(arguments: Scenario.allCases, Outcome.allCases)
    func aNewerOrderSurvivesALateRevocation(scenario: Scenario, outcome: Outcome) async throws {
        // „Inzwischen angemeldeter Vollimport“: Ein neuerer Auftrag hat die Kennung geschrieben, bevor der Abgleich den
        // Widerruf des alten meldet. Der Abgleich ersetzt dessen Kennung nicht.
        let rig = try await Rig()
        let coordinator = rig.coordinator(outcome: outcome)
        let (task, oldOrder) = try await startRun(rig, coordinator)
        let cache = rig.world.cache

        try await rig.revoke(scenario)
        try await rig.restore(scenario)
        let newer = try #require(try await cache.beginExternalProgrammeAttempt(
            entryID: rig.entry, at: EPGExternalFixtures.now, orderGuard: cache.orderCheck,
            loadAddress: { _ in "https://neu.example.test/guide.xml" }
        )).order
        #expect(newer.attemptID != oldOrder.attemptID)

        await coordinator.revokeRunningRun(cancelling: false)

        #expect(try rig.world.attempt(of: rig.entry).id == newer.attemptID, "die Kennung des neueren Auftrags blieb")
        #expect(try cache.orderCheck.admitMarker(newer), "der neuere Auftrag bleibt gültig")
        rig.latch.openUp()
        #expect(await task.value == .superseded, "der alte Lauf endet überholt")
        #expect(try cache.orderCheck.admitMarker(newer))
    }

    // MARK: - Der Abgleich beobachtet den Widerruf (Alphabet A-16, A-17)

    @Test func reconcileCancelsARunThatIsNoLongerWanted() async throws {
        let world = try CoordinatorWorld()
        let entry = try await world.addExternal()
        let latch = CoordinatorLatch()
        let coordinator = world.coordinator(download: world.download(latch: latch))
        let task = Task { await coordinator.syncNow(.external(entryID: entry)) }
        #expect(await coordinatorAwaitRunning(coordinator, .external(entryID: entry)))
        #expect(await coordinatorWaitUntil { await coordinator.runningAdmittedOrder() != nil })
        let order = try #require(await coordinator.runningAdmittedOrder())

        try await world.device.repository.setEnabled(entryID: entry, enabled: false)
        #expect(await reconcile(coordinator))

        #expect(await task.value == nil, "abgebrochen, kein Ergebnis und kein Fehlerstatus")
        #expect(try world.attempt(of: entry).id != order.attemptID, "die Kennung des widerrufenen Auftrags ist ersetzt")
        #expect(try world.attempt(of: entry).word == nil)
        #expect(try world.device.programmeRows(entry) == 0)
        // Die Quelle bleibt bedienbar: Nach dem Wiedereinschalten lädt ein neuer Abruf.
        try await world.device.repository.setEnabled(entryID: entry, enabled: true)
        let fresh = world.coordinator()
        #expect(await fresh.syncNow(.external(entryID: entry)) == .updated(count: 2, truncated: false))
    }

    @Test func reconcileCancelsARunWhoseAddressVersionChanged() async throws {
        let world = try CoordinatorWorld()
        let entry = try await world.addExternal()
        let latch = CoordinatorLatch()
        let coordinator = world.coordinator(download: world.download(latch: latch))
        let task = Task { await coordinator.syncNow(.external(entryID: entry)) }
        #expect(await coordinatorAwaitRunning(coordinator, .external(entryID: entry)))
        #expect(await coordinatorWaitUntil { await coordinator.runningAdmittedOrder() != nil })

        try await EPGAddressChange(sources: world.device.repository, cache: world.cache)
            .setAddress(entryID: entry, address: "https://neu.example.test/guide.xml")
        #expect(await reconcile(coordinator))

        #expect(await task.value == nil)
        #expect(try world.device.programmeRows(entry) == 0)
    }

    @Test func reconcileNeverInvalidatesANewerOrder() async throws {
        // A-17: Meldet sich ein neuer Auftrag an, während der Abgleich läuft, bleibt er gültig — der Abgleich sieht
        // eine wirksame Quelle und rührt die Kennung nicht an.
        let world = try CoordinatorWorld()
        let entry = try await world.addExternal()
        let cache = world.cache
        let coordinator = world.coordinator()
        let newer = try #require(try await cache.beginExternalProgrammeAttempt(
            entryID: entry, at: EPGExternalFixtures.now, orderGuard: cache.orderCheck,
            loadAddress: { _ in "https://neu.example.test/guide.xml" }
        )).order

        #expect(await reconcile(coordinator))

        #expect(try world.attempt(of: entry).id == newer.attemptID)
        #expect(try cache.orderCheck.admitMarker(newer))
    }
}
