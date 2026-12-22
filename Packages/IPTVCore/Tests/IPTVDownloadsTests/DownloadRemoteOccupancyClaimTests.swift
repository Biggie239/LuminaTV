import Foundation
import os
import Testing
import IPTVModels
@testable import IPTVSync
@testable import IPTVDownloads

/// Zweiter Teil von `DownloadRemoteOccupancyTests` (Dateilänge): Download gegen Download, Konten
/// ohne Grenze 1, die eigene Meldung nach außen und der Beobachterstrom für die Downloads-Liste.
/// Die Namensliste steht im Kopf von `DownloadRemoteOccupancyTests.swift`.
extension DownloadRemoteOccupancyTests {

    @Test func theLaterDownloadYieldsToTheEarlierOneAndTiesBreakOnDeviceID() {
        let early = Self.base
        let late = Self.base.addingTimeInterval(10)
        // Der fremde Download begann früher: Wir weichen.
        #expect(RemoteDownloadPrecedence.shouldYield(
            ownStart: late, ownID: "b", foreignStart: early, foreignID: "z"
        ))
        // Der fremde begann später: Wir bleiben.
        #expect(!RemoteDownloadPrecedence.shouldYield(
            ownStart: early, ownID: "z", foreignStart: late, foreignID: "a"
        ))
        // Gleiche Zeit: Die kleinere Gerätekennung bleibt, die größere weicht.
        #expect(RemoteDownloadPrecedence.shouldYield(
            ownStart: early, ownID: "b", foreignStart: early, foreignID: "a"
        ))
        #expect(!RemoteDownloadPrecedence.shouldYield(
            ownStart: early, ownID: "b", foreignStart: early, foreignID: "c"
        ))
        // Totalordnung: Nie weichen beide, nie bleiben beide.
        #expect(RemoteDownloadPrecedence.shouldYield(
            ownStart: early, ownID: "b", foreignStart: early, foreignID: "a"
        ) != RemoteDownloadPrecedence.shouldYield(
            ownStart: early, ownID: "a", foreignStart: early, foreignID: "b"
        ))
        #expect(!RemoteDownloadPrecedence.shouldYield(
            ownStart: early, ownID: "a", foreignStart: early, foreignID: "a"
        ))
    }

    @Test func aForeignEarlierDownloadSuspendsOurRunningTransfer() async throws {
        let fixture = try await running()
        let harness = fixture.harness
        defer { harness.transport.finish(); fixture.task.cancel() }
        let earlier = occupant(
            fixture.sourceID, .download, device: "ipad", started: Self.ownStart.addingTimeInterval(-60)
        )

        await harness.coordinator.remoteOccupancyChanged(snapshot([earlier], revision: 1))

        await waitUntil("Die Zeile wartet") {
            (try? await harness.snapshot(fixture.row.id))?.status == .suspended
        }
        let waiting = try #require(try await harness.snapshot(fixture.row.id))
        #expect(waiting.suspensionReason == .remoteDevice)
        #expect(waiting.currentAttemptID == fixture.attempt)
        #expect(await harness.transport.calls.contains(.suspend(fixture.attempt)))
    }

    @Test func aForeignLaterDownloadLeavesOurRunningTransferAlone() async throws {
        let fixture = try await running()
        let harness = fixture.harness
        defer { harness.transport.finish(); fixture.task.cancel() }
        let later = occupant(
            fixture.sourceID, .download, device: "ipad", started: Self.ownStart.addingTimeInterval(60)
        )

        await harness.coordinator.remoteOccupancyChanged(snapshot([later], revision: 1))
        await harness.coordinator.schedulePass()

        #expect(try await harness.snapshot(fixture.row.id)?.status == .downloading)
        #expect(await harness.transport.calls.contains(.suspend(fixture.attempt)) == false)
    }

    @Test func aRemotePresenceOnAMultiConnectionAccountChangesNothing() async throws {
        let sourceID = UUID()
        let harness = try newHarness()
        await harness.limits.set(.multiple, for: sourceID)
        let task = Task { await harness.coordinator.run() }
        defer { harness.transport.finish(); task.cancel() }
        let row = try await harness.enqueue(streamID: "film", sourceID: sourceID)
        await harness.coordinator.networkClassChanged(.unrestricted)
        await harness.coordinator.schedulePass()
        await waitUntil("Zeile läuft") {
            (try? await harness.snapshot(row.id))?.status == .downloading
        }
        let blocks = await harness.coordinator.remoteBlockUpdates()
        let (seen, collector) = collect(blocks)
        defer { collector.cancel() }

        await harness.coordinator.remoteOccupancyChanged(snapshot([occupant(sourceID)], revision: 1))
        await harness.coordinator.schedulePass()

        #expect(try await harness.snapshot(row.id)?.status == .downloading)
        #expect(await harness.transport.calls.contains(where: {
            if case .suspend = $0 { return true } else { return false }
        }) == false)
        #expect(await harness.coordinator.blockReason(forSource: sourceID, ownStart: nil) == nil)
        for _ in 0..<50 { await Task.yield() }
        #expect(seen.values.allSatisfy { $0.isEmpty }, "Ohne Grenze 1 gibt es keinen Blockierer zu zeigen.")
    }

    @Test func theOwnDeviceEchoedInASnapshotBlocksNothing() async throws {
        let fixture = try await running()
        let harness = fixture.harness
        defer { harness.transport.finish(); fixture.task.cancel() }

        await harness.coordinator.remoteOccupancyChanged(
            snapshot([occupant(fixture.sourceID, device: "own", name: "Dieses Gerät")], revision: 1)
        )
        await harness.coordinator.schedulePass()

        #expect(try await harness.snapshot(fixture.row.id)?.status == .downloading)
        #expect(await harness.coordinator.blockReason(forSource: fixture.sourceID, ownStart: nil) == nil)
    }

    @Test func theOwnTransferClaimAppearsAtBeginAndVanishesAtSuspension() async throws {
        let harness = try newHarness()
        let (seen, collector) = collect(await harness.coordinator.ownTransferClaimUpdates())
        let task = Task { await harness.coordinator.run() }
        defer { collector.cancel(); harness.transport.finish(); task.cancel() }
        await waitUntil("Der Strom meldet zuerst den Ist-Stand") { seen.values.count == 1 }
        #expect(seen.values.first == .some(nil))

        let sourceID = UUID()
        let row = try await harness.enqueue(streamID: "film", sourceID: sourceID)
        await harness.coordinator.networkClassChanged(.unrestricted)
        await harness.coordinator.schedulePass()
        await waitUntil("Zeile läuft") {
            (try? await harness.snapshot(row.id))?.status == .downloading
        }
        let attempt = try #require(try await harness.snapshot(row.id)?.currentAttemptID)
        await harness.transport.setResumable(attempt)
        await waitUntil("Die Meldung erscheint") { seen.values.count == 2 }
        let claim = try #require(seen.values.last ?? nil)
        #expect(claim.account == sourceID.uuidString)
        #expect(claim.attemptID == attempt)
        #expect(claim.startedAt == Self.ownStart, "Die Startzeit stammt aus dem Koordinator.")

        await harness.coordinator.beginPlaybackHold(sourceID: sourceID)
        await waitUntil("Zeile wartet") {
            (try? await harness.snapshot(row.id))?.status == .suspended
        }
        await waitUntil("Die Meldung endet") { seen.values.count == 3 }
        #expect(seen.values.last == .some(nil))
    }

    @Test func anAdoptedTransferPublishesItsClaimAfterReconcile() async throws {
        let harness = try newHarness()
        let row = try await harness.enqueue(allowsCellular: true)
        let attempt = UUID()
        try await harness.registry.apply(.claimed(attemptID: attempt), to: row.id)
        try await harness.registry.apply(
            .taskStarted(attemptID: attempt, expectedByteCount: nil), to: row.id
        )
        await harness.transport.setAlive([.allowsCellular: [attempt]])
        let (seen, collector) = collect(await harness.coordinator.ownTransferClaimUpdates())
        let task = Task { await harness.coordinator.run() }
        defer { collector.cancel(); harness.transport.finish(); task.cancel() }

        await waitUntil("Der Abgleich hat den Transfer übernommen und gemeldet") {
            (seen.values.last ?? nil) != nil
        }
        let claim = try #require(seen.values.last ?? nil)
        #expect(claim.attemptID == attempt)
        #expect(claim.account == row.sourceID?.uuidString)
        #expect(claim.startedAt == Self.ownStart)
    }

    @Test func theBlockingDeviceNameReachesTheListForQueuedAndSuspendedRows() async throws {
        let fixture = try await running()
        let harness = fixture.harness
        defer { harness.transport.finish(); fixture.task.cancel() }
        let (seen, collector) = collect(await harness.coordinator.remoteBlockUpdates())
        defer { collector.cancel() }
        await waitUntil("Der Strom meldet zuerst den Ist-Stand") { seen.values.count == 1 }
        #expect(seen.values.first?.isEmpty == true)
        // Eine zweite Zeile derselben Quelle wartet in der Warteschlange.
        let queued = try await harness.enqueue(streamID: "zweite", sourceID: fixture.sourceID)

        await harness.coordinator.remoteOccupancyChanged(
            snapshot([occupant(fixture.sourceID, name: "iPad")], revision: 1)
        )
        await waitUntil("Die laufende Zeile wartet") {
            (try? await harness.snapshot(fixture.row.id))?.suspensionReason == .remoteDevice
        }
        await expectQueued(queued, in: harness)
        await waitUntil("Der Gerätename erreicht die Liste") {
            seen.values.last == [fixture.sourceID: "iPad"]
        }

        await harness.coordinator.remoteOccupancyChanged(snapshot(revision: 2))
        await waitUntil("Der Name verschwindet mit der Belegung") {
            seen.values.last?.isEmpty == true
        }
    }

    @Test func aQueuedRowWaitsWhileAnotherDevicePlaysTheSameAccount() async throws {
        let harness = try newHarness()
        let task = Task { await harness.coordinator.run() }
        defer { harness.transport.finish(); task.cancel() }
        let sourceID = UUID()
        await harness.coordinator.networkClassChanged(.unrestricted)
        await harness.coordinator.remoteOccupancyChanged(snapshot([occupant(sourceID)], revision: 1))

        let row = try await harness.enqueue(streamID: "film", sourceID: sourceID)
        await harness.coordinator.schedulePass()

        await expectQueued(row, in: harness)
        #expect(await harness.transport.begunAttempts.isEmpty)
    }

    @Test func aQueuedRowWaitsWhileAnotherDeviceDownloadsTheSameAccount() async throws {
        let harness = try newHarness()
        let task = Task { await harness.coordinator.run() }
        defer { harness.transport.finish(); task.cancel() }
        let sourceID = UUID()
        await harness.coordinator.networkClassChanged(.unrestricted)
        await harness.coordinator.remoteOccupancyChanged(
            snapshot([occupant(sourceID, .download)], revision: 1)
        )

        let row = try await harness.enqueue(streamID: "film", sourceID: sourceID)
        await harness.coordinator.schedulePass()

        await expectQueued(row, in: harness)
        #expect(await harness.transport.begunAttempts.isEmpty)
    }

    @Test func anIdleSnapshotResumesTheWaitingRowWithTheSameAttempt() async throws {
        let fixture = try await running()
        let harness = fixture.harness
        defer { harness.transport.finish(); fixture.task.cancel() }
        await harness.transport.setResumable(fixture.attempt)

        await harness.coordinator.remoteOccupancyChanged(
            snapshot([occupant(fixture.sourceID)], revision: 1)
        )
        await waitUntil("Zeile wartet") {
            (try? await harness.snapshot(fixture.row.id))?.status == .suspended
        }
        await harness.coordinator.schedulePass()
        #expect(try await harness.snapshot(fixture.row.id)?.status == .suspended)

        await harness.coordinator.remoteOccupancyChanged(snapshot(revision: 2))

        await waitUntil("Die Zeile läuft wieder") {
            (try? await harness.snapshot(fixture.row.id))?.status == .downloading
        }
        let resumed = try #require(try await harness.snapshot(fixture.row.id))
        #expect(resumed.currentAttemptID == fixture.attempt, "Dieselbe Kennung wird fortgesetzt.")
        #expect(resumed.suspensionReason == nil)
        #expect(await harness.transport.begunWithResume == [fixture.attempt])
    }

    // MARK: - Nachbesserungen (PR #627)

    @Test func anExpiredEntryStillReleasesItsRowWhenTheNextSnapshotReplacesTheTable() async throws {
        let harness = try newHarness()
        let task = Task { await harness.coordinator.run() }
        defer { harness.transport.finish(); task.cancel() }
        let sourceID = UUID()
        // Der Start ist nachweislich durch, bevor etwas angelegt wird: Kein Abgleich-Durchlauf
        // kann die Zeile später starten — nur noch die Tabellen-Ersetzung unten darf es.
        await waitUntil("Der Startabgleich ist durch") { await harness.coordinator.schedulerIsReady }
        await harness.coordinator.networkClassChanged(.unrestricted)
        await harness.coordinator.remoteOccupancyChanged(snapshot([occupant(sourceID)], revision: 1))
        let row = try await harness.enqueue(streamID: "film", sourceID: sourceID)
        await harness.coordinator.schedulePass()
        await expectQueued(row, in: harness)
        #expect(await harness.transport.begunAttempts.isEmpty)

        // Die Zeit vergeht, der Wecker feuert aber nicht; dann kommt die Aufnahme „idle".
        harness.clock.advance(by: .seconds(301))
        await harness.coordinator.remoteOccupancyChanged(snapshot(revision: 2))

        await waitUntil("Die Zeile läuft ohne weiteren Anstoß") {
            (try? await harness.snapshot(row.id))?.status == .downloading
        }
    }

    @Test func aLateTimerCallbackDoesNotOrphanTheCurrentTimer() async throws {
        let harness = try newHarness()
        let task = Task { await harness.coordinator.run() }
        defer { harness.transport.finish(); task.cancel() }
        let sourceID = UUID()
        await harness.coordinator.networkClassChanged(.unrestricted)
        await harness.coordinator.remoteOccupancyChanged(snapshot([occupant(sourceID)], revision: 1))
        let late = harness.deadlines.detachPending()
        #expect(late.count == 1)

        await harness.coordinator.remoteOccupancyChanged(
            snapshot([occupant(sourceID, ttl: 600)], revision: 2)
        )
        #expect(harness.deadlines.pendingCount == 1)
        let armed = harness.deadlines.armedCount

        harness.clock.advance(by: .seconds(301))
        await harness.deadlines.fireDetached(late)

        #expect(harness.deadlines.pendingCount == 1, "Genau ein Wecker, der aktuelle.")
        #expect(harness.deadlines.armedCount == armed, "Der späte Rückruf stellt nichts neu.")
    }

    @Test func aColdStartAdoptionEnforcesAKnownRemoteBlockExactlyOnce() async throws {
        let vorlauf = try DownloadHarness(persistentStore: true)
        let row = try await vorlauf.enqueue(streamID: "cold-remote")
        let attempt = UUID()
        try await vorlauf.registry.apply(.claimed(attemptID: attempt), to: row.id)
        try await vorlauf.registry.apply(
            .taskStarted(attemptID: attempt, expectedByteCount: 10_000), to: row.id
        )
        try await vorlauf.registry.apply(
            .progressed(attemptID: attempt, byteCount: 1_000, expectedByteCount: 10_000), to: row.id
        )
        let sourceID = try #require(row.sourceID)

        let harness = try DownloadHarness(coldStartOf: vorlauf)
        await harness.transport.setAlive([.wifiOnly: [attempt]])
        await harness.transport.setResumable(attempt)
        await harness.coordinator.networkClassChanged(.unrestricted)
        // Die Fremdbelegung ist bekannt, bevor der Abgleich den Transfer übernimmt.
        await harness.coordinator.remoteOccupancyChanged(snapshot([occupant(sourceID)], revision: 1))
        let runTask = Task { await harness.coordinator.run() }
        defer { harness.transport.finish(); runTask.cancel() }

        await waitUntil("Die Zeile ist wegen des anderen Geräts zurückgestellt") {
            let current = try? await harness.snapshot(row.id)
            return current?.status == .suspended && current?.suspensionReason == .remoteDevice
        }
        let suspends = await harness.transport.calls.filter { $0 == .suspend(attempt) }.count
        #expect(suspends == 1)

        await harness.coordinator.remoteOccupancyChanged(
            snapshot([occupant(sourceID)], revision: 2)
        )
        let after = await harness.transport.calls.filter { $0 == .suspend(attempt) }.count
        #expect(after == 1, "Dieselbe Belegung löst nichts mehr aus.")
    }
}

// MARK: - Rückgabe von `remoteOccupancyChanged` (B-860 PR 3b)

extension DownloadRemoteOccupancyTests {

    @Test func remoteOccupancyChangedReportsWhetherArrivedAccountsPaused() async throws {
        // Gelungene Pause: `true`.
        let paused = try await running()
        defer { paused.harness.transport.finish(); paused.task.cancel() }
        let playing = occupant(paused.sourceID, .playback, device: "ipad")
        let okay = await paused.harness.coordinator.remoteOccupancyChanged(snapshot([playing], revision: 1))
        #expect(okay)
        #expect(try await paused.harness.snapshot(paused.row.id)?.suspensionReason == .remoteDevice)
        // Nichts Neues (dieselbe Belegung, höhere Revision) und eine veraltete Aufnahme: nichts zu pausieren.
        #expect(await paused.harness.coordinator.remoteOccupancyChanged(snapshot([playing], revision: 2)))
        #expect(await paused.harness.coordinator.remoteOccupancyChanged(snapshot([], revision: 1)))

        // Misslungene Pause (die Absicht ließ sich nicht speichern): `false`.
        let failing = try await running()
        defer { failing.harness.transport.finish(); failing.task.cancel() }
        await failing.harness.registry.failNextApplies(3)
        let failed = await failing.harness.coordinator.remoteOccupancyChanged(
            snapshot([occupant(failing.sourceID, .playback, device: "ipad")], revision: 1)
        )
        #expect(failed == false)
    }
}
