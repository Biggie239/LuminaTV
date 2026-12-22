import Foundation
import SwiftData
import Testing
import IPTVModels
@testable import IPTVSync

/// B-905 PR 5c, E-2 (b) für Anbieter-Läufe und der Weg über den Abgleich.
extension EPGOrderRevocationTests {
    // MARK: - Anbieter-Lauf (E-2 (b) gilt für jeden laufenden Auftrag)

    /// Ein Anbieter-Abruf, der sich über den echten Weg anmeldet (wie der Importer), an einem Riegel wartet, der einen
    /// Abbruch ignoriert, und dann an der **echten** Auftragsprüfung scheitert oder besteht.
    private func providerRun(
        _ fx: AdoptionFixture, latch: CoordinatorLatch, outcome: Outcome
    ) -> @Sendable (UUID, Bool) async throws -> ProgrammeRefreshOutcome {
        let cache = fx.cache
        return { playlist, _ in
            let order = try await cache.beginProgrammeAttempt(
                storeID: playlist, purpose: .import, at: EPGExternalFixtures.now, orderGuard: cache.orderCheck
            )
            guard let order else { return .superseded }
            await latch.waitIgnoringCancellation()
            switch outcome {
            case .success: return try cache.orderCheck.admitMarker(order) ? .refreshed(programmeCount: 1) : .superseded
            case .failure:
                let recorded = try await cache.recordProgrammeFailure(order: order, word: .download, orderGuard: cache.orderCheck)
                return recorded ? .failed : .superseded
            }
        }
    }

    private struct ProviderRig {
        let fx: AdoptionFixture
        let latch: CoordinatorLatch
        let coordinator: EPGRefreshCoordinator
    }

    private func providerRig(_ outcome: Outcome) async throws -> ProviderRig {
        let fx = try await AdoptionFixture.withStore()
        try await fx.device.repository.setProviderEnabled(playlist: fx.playlist.id, enabled: true)
        let latch = CoordinatorLatch()
        return ProviderRig(fx: fx, latch: latch, coordinator: fx.coordinator(provider: providerRun(fx, latch: latch, outcome: outcome)))
    }

    @Test(arguments: Outcome.allCases)
    func theObservedRevocationKeepsAnOldProviderOrderInvalid(outcome: Outcome) async throws {
        let rig = try await providerRig(outcome)
        let (fx, latch, coordinator) = (rig.fx, rig.latch, rig.coordinator)
        let target = EPGRefreshTarget.provider(playlist: fx.playlist.id)
        let task = Task { await coordinator.syncNow(target) }
        #expect(await coordinatorAwaitRunning(coordinator, target))
        #expect(await coordinatorWaitUntil { await coordinator.runningAdmittedOrder() != nil })

        try await fx.device.repository.setProviderEnabled(playlist: fx.playlist.id, enabled: false)
        await coordinator.revokeRunningRun(cancelling: false)
        try await fx.device.repository.setProviderEnabled(playlist: fx.playlist.id, enabled: true)
        latch.openUp()

        #expect(await task.value == .superseded, "Anbieter an → aus → an: der alte Auftrag gilt nicht wieder")
        #expect(try fx.meta(fx.playlist.id)?.programmeFailureWord == nil)
    }

    @Test(arguments: Outcome.allCases)
    func withoutTheObservationAProviderOrderBecomesValidAgain(outcome: Outcome) async throws {
        let rig = try await providerRig(outcome)
        let (fx, latch, coordinator) = (rig.fx, rig.latch, rig.coordinator)
        let target = EPGRefreshTarget.provider(playlist: fx.playlist.id)
        let task = Task { await coordinator.syncNow(target) }
        #expect(await coordinatorAwaitRunning(coordinator, target))
        #expect(await coordinatorWaitUntil { await coordinator.runningAdmittedOrder() != nil })

        try await fx.device.repository.setProviderEnabled(playlist: fx.playlist.id, enabled: false)
        try await fx.device.repository.setProviderEnabled(playlist: fx.playlist.id, enabled: true)
        latch.openUp()

        #expect(await task.value != .superseded, "Gegenprobe: ohne beobachteten Widerruf gilt er wieder")
    }

    @Test(arguments: Outcome.allCases)
    func aFullImportRegisteredMeanwhileStaysValidAgainstALateProviderRevocation(outcome: Outcome) async throws {
        let rig = try await providerRig(outcome)
        let (fx, latch, coordinator) = (rig.fx, rig.latch, rig.coordinator)
        let target = EPGRefreshTarget.provider(playlist: fx.playlist.id)
        let task = Task { await coordinator.syncNow(target) }
        #expect(await coordinatorAwaitRunning(coordinator, target))
        #expect(await coordinatorWaitUntil { await coordinator.runningAdmittedOrder() != nil })
        let cache = fx.cache

        try await fx.device.repository.setProviderEnabled(playlist: fx.playlist.id, enabled: false)
        try await fx.device.repository.setProviderEnabled(playlist: fx.playlist.id, enabled: true)
        // Ein Vollimport meldet sich in seiner eigenen Task an: Der Beobachter des Laufs sieht ihn nie.
        let full = try #require(try await Task {
            try await cache.beginProgrammeAttempt(
                storeID: fx.playlist.id, purpose: .import, at: EPGExternalFixtures.now, orderGuard: cache.orderCheck
            )
        }.value)
        #expect(await coordinator.runningAdmittedOrder()?.attemptID != full.attemptID, "nicht dem Lauf zugeordnet")

        await coordinator.revokeRunningRun(cancelling: false)

        #expect(try cache.orderCheck.admitMarker(full), "der Auftrag des Vollimports bleibt gültig")
        latch.openUp()
        #expect(await task.value == .superseded)
        #expect(try cache.orderCheck.admitMarker(full))
    }

    // MARK: - Über den Abgleich: Schritt 5 entscheidet, ein neuerer Auftrag meldet sich mittendrin

    private final class NewerOrderBox: @unchecked Sendable {
        private let lock = NSLock()
        private var stored: EPGOrder?
        var order: EPGOrder? {
            get { lock.withLock { stored } }
            set { lock.withLock { stored = newValue } }
        }
    }

    @Test func aNewerOrderRegisteredDuringTheReconcileRevocationSurvivesIt() async throws {
        // Ein echter laufender Auftrag wird unwirksam, der Abgleich bricht ihn ab; genau zwischen Abbruch und
        // Kennungsersetzung meldet sich ein neuerer Auftrag an. Die Ersetzung ist bedingt: Sie lässt ihn gelten.
        let world = try CoordinatorWorld()
        let entry = try await world.addExternal()
        let cache = world.cache
        let newer = NewerOrderBox()
        let latch = CoordinatorLatch()
        let coordinator = world.coordinator(download: world.download(latch: latch), beforeRevocation: {
            try? await world.device.repository.setEnabled(entryID: entry, enabled: true)
            newer.order = try? await cache.beginExternalProgrammeAttempt(
                entryID: entry, at: EPGExternalFixtures.now, orderGuard: cache.orderCheck,
                loadAddress: { _ in "https://neu.example.test/guide.xml" }
            )?.order
        })
        let task = Task { await coordinator.syncNow(.external(entryID: entry)) }
        #expect(await coordinatorAwaitRunning(coordinator, .external(entryID: entry)))
        #expect(await coordinatorWaitUntil { await coordinator.runningAdmittedOrder() != nil })
        let old = try #require(await coordinator.runningAdmittedOrder())
        try await world.device.repository.setEnabled(entryID: entry, enabled: false)

        #expect(await reconcile(coordinator))

        let registered = try #require(newer.order)
        #expect(registered.attemptID != old.attemptID)
        #expect(try world.attempt(of: entry).id == registered.attemptID, "die Kennung des neueren Auftrags blieb")
        #expect(try cache.orderCheck.admitMarker(registered), "der neuere Auftrag bleibt gültig")
        latch.openUp()
        let result = await task.value
        #expect(result == nil || result == .superseded, "der alte Lauf endet abgebrochen oder überholt")
    }

    @Test(arguments: Outcome.allCases)
    func aNewerProviderOrderRegisteredDuringTheReconcileRevocationSurvivesIt(outcome: Outcome) async throws {
        let fx = try await AdoptionFixture.withStore()
        try await fx.device.repository.setProviderEnabled(playlist: fx.playlist.id, enabled: true)
        let latch = CoordinatorLatch()
        let cache = fx.cache
        let playlist = fx.playlist.id
        let newer = NewerOrderBox()
        let coordinator = fx.coordinator(
            beforeRevocation: {
                try? await fx.device.repository.setProviderEnabled(playlist: playlist, enabled: true)
                // Der Vollimport meldet sich in seiner eigenen Task an: Der Beobachter des Laufs sieht ihn nie.
                newer.order = try? await Task {
                    try await cache.beginProgrammeAttempt(
                        storeID: playlist, purpose: .import, at: EPGExternalFixtures.now, orderGuard: cache.orderCheck
                    )
                }.value
            },
            provider: providerRun(fx, latch: latch, outcome: outcome)
        )
        let target = EPGRefreshTarget.provider(playlist: playlist)
        let task = Task { await coordinator.syncNow(target) }
        #expect(await coordinatorAwaitRunning(coordinator, target))
        #expect(await coordinatorWaitUntil { await coordinator.runningAdmittedOrder() != nil })
        try await fx.device.repository.setProviderEnabled(playlist: playlist, enabled: false)

        #expect(await reconcile(coordinator, playlists: [fx.playlist]))

        let registered = try #require(newer.order)
        #expect(try fx.meta(playlist)?.lastProgrammeAttemptID == registered.attemptID)
        #expect(try cache.orderCheck.admitMarker(registered), "der Vollimport bleibt gültig")
        latch.openUp()
        let result = await task.value
        #expect(result == nil || result == .superseded)
        #expect(try cache.orderCheck.admitMarker(registered))
    }
}
