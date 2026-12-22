import Foundation
import Testing
import IPTVModels
@testable import IPTVSync
@testable import IPTVDownloads

/// Der Löschlebenszyklus eines bereits entschiedenen Downloads mit noch lebendem Ersatzauftrag.
@Suite struct DownloadRemovalBarrierTests {
    private struct FinishingFixture {
        let row: DownloadSnapshot
        let candidate: UUID
        let replacement: UUID
    }

    @Test("Löschen hält den Slot bis zum terminalen Ersatzereignis")
    func removalKeepsTheSlotUntilTheReplacementEnds() async throws {
        let harness = try DownloadHarness()
        let completed = try await completedRowWithLiveReplacement(in: harness)
        let successor = try await harness.enqueue(streamID: "successor")
        await harness.transport.setAlive([.wifiOnly: [completed.replacement]])
        await harness.transport.setEmitsCancellationEvent(false)
        let cancelGate = TestSignal()
        await harness.transport.setCancelGate(cancelGate)

        let removal = Task { await harness.coordinator.remove(id: completed.row.id) }
        await waitUntil("Der Ersatzabbruch wartet am Transport") {
            await harness.transport.isWaitingInCancel
        }

        let duringRemoval: DownloadSnapshot?
        let claim: DownloadClaimOutcome
        do {
            duringRemoval = try await harness.snapshot(completed.row.id)
            claim = try await harness.registry.claimNextRunnable(networkClass: .unrestricted)
        } catch {
            await cancelGate.open()
            _ = await removal.value
            throw error
        }

        #expect(duringRemoval?.status == .removing)
        #expect(duringRemoval?.retainedAttemptIDs == [completed.replacement])
        guard case let .idle(reason, _) = claim else {
            Issue.record("Während des offenen Ersatzabbruchs wurde ein Nachfolger beansprucht")
            await cancelGate.open()
            _ = await removal.value
            return
        }
        #expect(reason == .slotOccupied)

        await cancelGate.open()
        #expect(await removal.value == .done)
        await harness.coordinator.handleTaskCancelled(attemptID: completed.replacement)

        #expect(try await harness.snapshot(completed.row.id) == nil)
        let claimed = try await harness.registry.claimNextRunnable(networkClass: .unrestricted)
        #expect(claimed.claimedRow?.id == successor.id)
    }

    @Test("Ein Kaltstart hält die Löschzeile bis zum terminalen Ersatzereignis")
    func coldStartKeepsTheRemovalBarrierUntilTheReplacementEnds() async throws {
        let harness = try DownloadHarness()
        let finishing = try await finishingRowWithLiveReplacement(in: harness)
        let removal = try await harness.registry.apply(
            .userRequestedRemove, to: finishing.row.id
        )
        #expect(removal.accepted)
        #expect(removal.snapshot?.status == .removing)
        #expect(removal.snapshot?.retainedAttemptIDs == [finishing.replacement])
        let successor = try await harness.enqueue(streamID: "cold-successor")
        await harness.transport.setAlive([.wifiOnly: [finishing.replacement]])
        await harness.transport.setEmitsCancellationEvent(false)

        let restarted = DownloadCoordinator(
            registry: harness.registry,
            fileStore: harness.fileStore,
            transport: harness.transport,
            resolver: harness.resolver,
            sources: harness.sources,
            connectionLimits: ConnectionLimitProviderFake(),
            deadlines: harness.deadlines,
            redirects: harness.redirects,
            synthesizer: harness.synthesizer,
            // Dieselbe Quelle wie der Harness-Koordinator — der zweite Lauf erbt App- und Netzlage.
            appPhase: { harness.appPhase.current() },
            networkClass: harness.networkSource.query
        )
        await restarted.networkClassChanged(.unrestricted)
        let run = Task { await restarted.run() }
        defer {
            harness.transport.finish()
            run.cancel()
        }
        await waitUntil("Der Startabgleich ist vollständig abgeschlossen") {
            await restarted.schedulerIsReady
        }

        let persisted = try await harness.snapshot(finishing.row.id)
        #expect(persisted?.status == .removing)
        #expect(persisted?.currentAttemptID == finishing.replacement)
        #expect(persisted?.retainedAttemptIDs.isEmpty == true)
        #expect(try await harness.snapshot(successor.id)?.status == .queued)
    }

    private func completedRowWithLiveReplacement(
        in harness: DownloadHarness
    ) async throws -> (row: DownloadSnapshot, replacement: UUID) {
        let finishing = try await finishingRowWithLiveReplacement(in: harness)
        let path = try #require(finishing.row.relativeFilePath)
        let byteCount = try harness.fileStore.promote(
            attemptID: finishing.candidate, to: path, expectedByteCount: 4_000
        )
        let stored = try await harness.registry.apply(
            .stored(attemptID: finishing.candidate, byteCount: byteCount),
            to: finishing.row.id
        )
        let completed = try #require(stored.snapshot)
        #expect(completed.status == .completed)
        #expect(completed.retainedAttemptIDs == [finishing.replacement])
        return (completed, finishing.replacement)
    }

    private func finishingRowWithLiveReplacement(
        in harness: DownloadHarness
    ) async throws -> FinishingFixture {
        let queued = try await harness.enqueue(streamID: UUID().uuidString)
        let candidate = UUID()
        try await harness.registry.apply(.claimed(attemptID: candidate), to: queued.id)
        try await harness.registry.apply(
            .reconciledTaskMissing(attemptID: candidate), to: queued.id
        )
        let replacement = try #require(
            try await harness.registry.claimNextRunnable(networkClass: .unrestricted)
                .claimedRow?.currentAttemptID
        )
        try await harness.registry.apply(
            .taskStarted(attemptID: replacement, expectedByteCount: 4_000), to: queued.id
        )
        try harness.stage(candidate, byteCount: 4_000)
        let staged = try await harness.registry.apply(
            .fileStaged(attemptID: candidate, containerExtension: "mp4"), to: queued.id
        )
        let finishing = try #require(staged.snapshot)
        #expect(finishing.status == .finishing)
        #expect(finishing.currentAttemptID == candidate)
        #expect(finishing.retainedAttemptIDs == [replacement])
        return FinishingFixture(
            row: finishing, candidate: candidate, replacement: replacement
        )
    }
}
