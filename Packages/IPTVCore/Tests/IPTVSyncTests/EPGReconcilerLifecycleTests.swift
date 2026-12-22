import Foundation
import SwiftData
import Testing
import IPTVModels
@testable import IPTVSync

/// B-905 PR 5c, Plan §23.5 Alphabet A: Läufe, Abbruch, Reset und das Ereignis. Dazu die Auslöser-Kennung
/// (`EPGReadStateID`). Jede Warte-Stelle hat eine Frist.
@Suite struct EPGReconcilerLifecycleTests {
    // MARK: - A-19 ein Durchlauf zur Zeit

    @Test func aRequestDuringARunLeadsToExactlyOneMoreRun() async throws {
        let world = try CoordinatorWorld()
        let latch = CoordinatorLatch()
        let started = ReconcileCallCounter()
        let steps = ReconcileStepRecorder()
        steps.onStep = { step in
            guard step == .removeCaches else { return }
            started.bump()
            if started.count == 1 { try? await latch.wait() }
        }
        let coordinator = world.coordinator(beforeReconcileStep: steps.hook)

        await coordinator.requestReconcile(playlists: [])
        #expect(await coordinatorWaitUntil { started.count == 1 })
        for _ in 0..<5 { await coordinator.requestReconcile(playlists: []) }
        #expect(await coordinator.reconcileRunCount == 1, "währenddessen startet kein zweiter Lauf")

        latch.openUp()
        #expect(await reconcileSettles(coordinator))

        #expect(await coordinator.reconcileRunCount == 2, "fünf Anforderungen während des Laufs: genau ein weiterer")
        #expect(await coordinator.reconcileMaxOverlap == 1)
    }

    @Test func runsNeverOverlap() async throws {
        let world = try CoordinatorWorld()
        let steps = ReconcileStepRecorder()
        steps.onStep = { _ in try? await Task.sleep(for: .milliseconds(2)) }
        let coordinator = world.coordinator(beforeReconcileStep: steps.hook)

        await withTaskGroup(of: Void.self) { group in
            for _ in 0..<16 { group.addTask { await coordinator.requestReconcile(playlists: []) } }
        }
        #expect(await reconcileSettles(coordinator))

        #expect(await coordinator.reconcileMaxOverlap == 1)
        #expect(await coordinator.reconcileRunCount >= 1)
    }

    // MARK: - A-20 Abbruch an jeder Schrittgrenze

    @Test(arguments: EPGReconcileStep.allCases)
    func aCancelledRunLeavesEveryStepRepeatable(cancelAt: EPGReconcileStep) async throws {
        let fx = try await AdoptionFixture.withStore()
        try await fx.switchProviderOff()
        let deleted = try await fx.device.addDeletedSources(count: 3)
        let steps = ReconcileStepRecorder()
        let coordinator = fx.coordinator(beforeReconcileStep: steps.hook)
        steps.onStep = { step in
            if step == cancelAt { await coordinator.cancelAll() }
        }

        #expect(await reconcile(coordinator, playlists: [fx.playlist]))
        #expect(!steps.steps.contains { $0.rawValue > cancelAt.rawValue }, "nach dem Abbruch läuft kein Schritt mehr")

        steps.onStep = nil
        #expect(await reconcile(coordinator, playlists: [fx.playlist]))

        #expect(try fx.rowCount(sourceID: fx.playlist.id) == 0, "das Räumen holt der Wiederholungslauf nach")
        #expect(deleted.allSatisfy { !fx.device.hasVersion($0.entry, $0.versions[0]) }, "ebenso der Purge")
    }

    // MARK: - A-21 Reset zwischen den Schritten

    @Test func aResetBetweenStepsStopsTheRun() async throws {
        let fx = try await AdoptionFixture.withStore()
        try await fx.switchProviderOff()
        let gate = ActivityQuiesce()
        let steps = ReconcileStepRecorder()
        steps.onStep = { step in if step == .clear { gate.engage() } }
        let coordinator = fx.coordinator(beforeReconcileStep: steps.hook)

        await ActivityQuiesce.$current.withValue(gate) { await coordinator.requestReconcile(playlists: [fx.playlist]) }
        #expect(await reconcileSettles(coordinator))

        #expect(try fx.rowCount(sourceID: fx.playlist.id) == 1, "der Reset hielt den Lauf vor dem Räumen an")
        #expect(!steps.steps.contains(.cancelUnwanted) && !steps.steps.contains(.publishEvent))
    }

    // MARK: - A-18 Ereignis

    @Test func theReadOrderEventFiresOnlyOnChange() async throws {
        let fx = try await AdoptionFixture.withStore()
        let events = ReconcileCallCounter()
        let coordinator = fx.coordinator(postReadOrderEvent: { events.bump() })
        let playlists = [fx.playlist]

        #expect(await reconcile(coordinator, playlists: playlists))
        #expect(events.count == 0, "im ersten Durchlauf nie")
        #expect(await reconcile(coordinator, playlists: playlists))
        #expect(events.count == 0, "ohne Änderung kein Ereignis")

        try await fx.device.deliver([epgRow(.create, UUID(), at: 10, name: "Neu", version: UUID(), flag: true, index: 0)])
        #expect(await reconcile(coordinator, playlists: playlists))
        #expect(events.count == 1, "eine neue Zeile (lokal oder aus iCloud) ändert den Zustand")
        #expect(await reconcile(coordinator, playlists: playlists))
        #expect(events.count == 1)
    }

    @Test(arguments: [true, false])
    func aMarkerFieldChangeWithIdenticalIDsFiresTheEvent(wasSet: Bool) async throws {
        // `epgOverrideSetAt` ändert sich bei gleicher Playlist-Kennung und ohne neue Änderungszeile (§4.2 Regel 3).
        let fx = try await AdoptionFixture.withStore()
        try fx.setMarker(wasSet ? epgT0 : nil)
        let events = ReconcileCallCounter()
        let coordinator = fx.coordinator(postReadOrderEvent: { events.bump() })
        #expect(await reconcile(coordinator, playlists: [fx.playlist]))
        #expect(events.count == 0)

        try fx.setMarker(wasSet ? nil : epgT0)
        #expect(await reconcile(coordinator, playlists: [fx.playlist]))

        #expect(events.count == 1)
    }

    @Test func anAbortedRunNeitherPostsNorMovesTheBase() async throws {
        let fx = try await AdoptionFixture.withStore()
        let events = ReconcileCallCounter()
        let steps = ReconcileStepRecorder()
        let coordinator = fx.coordinator(beforeReconcileStep: steps.hook, postReadOrderEvent: { events.bump() })
        #expect(await reconcile(coordinator, playlists: [fx.playlist]))
        try await fx.device.deliver([epgRow(.create, UUID(), at: 10, name: "Neu", version: UUID(), flag: true, index: 0)])
        steps.onStep = { step in if step == .publishEvent { await coordinator.cancelAll() } }

        #expect(await reconcile(coordinator, playlists: [fx.playlist]))
        #expect(events.count == 0, "ein Abbruch vor Schritt 6 sendet nichts")

        steps.onStep = nil
        #expect(await reconcile(coordinator, playlists: [fx.playlist]))
        #expect(events.count == 1, "die Vergleichsbasis blieb stehen: Der nächste Lauf meldet die Änderung")
    }

    // MARK: - Auslöser-Kennung (Paketteil; die App-Kennung baut aus denselben Eingaben)

    @Test func theStateIDIgnoresOrderAndCountsDuplicatesOnce() {
        let ids = (0..<20).map { _ in UUID() }
        let reversed = EPGReadStateID(changeIDs: ids.reversed(), sources: [])
        let plain = EPGReadStateID(changeIDs: ids, sources: [])
        let duplicated = EPGReadStateID(changeIDs: ids + ids.prefix(5), sources: [])
        #expect(plain == reversed)
        #expect(plain == duplicated, "doppelt eintreffende Zeilen zählen einmal")
    }

    @Test func theStateIDChangesWithEveryDeliveredRowAndWhenRowsAreReplacedByAsManyNewOnes() {
        let ids = (0..<20).map { _ in UUID() }
        let base = EPGReadStateID(changeIDs: ids, sources: [])
        #expect(base != EPGReadStateID(changeIDs: ids + [UUID()], sources: []), "eine Zeile mehr")
        var replaced = ids
        replaced[7] = UUID()
        #expect(replaced.count == ids.count)
        #expect(base != EPGReadStateID(changeIDs: replaced, sources: []), "gleich viele, aber andere Zeilen")
    }

    @Test func theStateIDFollowsTheLegacyFieldOfTheAuthoritativeRow() {
        let playlist = Source(kind: .m3uURL, displayName: "P")
        let without = EPGReadStateID(changeIDs: [], sources: [playlist])
        playlist.epgOverrideSetAt = epgT0
        let with = EPGReadStateID(changeIDs: [], sources: [playlist])
        #expect(without != with, "Marker gesetzt: andere Lesereihenfolge (Regel 3)")
        playlist.epgOverrideSetAt = epgT0.addingTimeInterval(60)
        #expect(with == EPGReadStateID(changeIDs: [], sources: [playlist]), "ein anderes Datum ändert die Reihenfolge nicht")
    }
}
