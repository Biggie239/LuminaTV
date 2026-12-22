import Foundation
import Testing
import IPTVModels
@testable import IPTVSync
@testable import IPTVDownloads

/// Der Lease als Besitz (B-624, PR 4).
///
/// Diese Suite existiert wegen zweier Fehler in Folge am selben Mechanismus. Beide hatten
/// dieselbe Wurzel: Der Lease wurde als **Kennung in einem geteilten Feld** geführt, und zwei
/// überlappende Ladeversuche konnten sich gegenseitig ins Handwerk pfuschen — einmal so, dass die
/// Datei während der Wiedergabe löschbar wurde, einmal so, dass sie für immer unlöschbar blieb.
///
/// Der Besitz ist deshalb ein eigener Typ mit einer Eigenschaft statt einer Regel: **Freigabe
/// wirkt genau einmal.**
@Suite struct DownloadLeaseHandleTests {

    @Test func aHandleReleasesExactlyOnce() async {
        let count = Counter()
        let handle = DownloadLeaseHandle(downloadID: UUID()) { await count.increment() }

        await handle.release()
        await handle.release()
        await handle.release()

        // Zweimal freizugeben senkte den gezählten Lease unter den tatsächlichen Stand — und
        // öffnete damit dieselbe Lücke von der anderen Seite: Ein noch spielender Titel wäre
        // löschbar.
        #expect(await count.value == 1)
    }

    @Test func twoHandlesForTheSameDownloadReleaseIndependently() async {
        // Der Überlappungsfall: Zwei Läufe halten denselben Titel. Der Zähler steht auf zwei und
        // muss zweimal sinken — die Handles dürfen sich nicht gegenseitig für erledigt halten.
        let count = Counter()
        let downloadID = UUID()
        let first = DownloadLeaseHandle(downloadID: downloadID) { await count.increment() }
        let second = DownloadLeaseHandle(downloadID: downloadID) { await count.increment() }

        await first.release()
        #expect(await count.value == 1)
        await second.release()
        #expect(await count.value == 2)
    }

    @Test func aPlaybackHoldHandleReleasesOnceAndKeepsItsSourceOverATransfer() async throws {
        // B-859 PR 2: Die Wiedergabe-Sperre einer Quelle teilt sich den Besitz-Typ — einmal
        // freigeben, einmal übergeben (Bild-in-Bild), und die Übergabe behält die Quelle.
        let count = Counter()
        let sourceID = UUID()
        let screen = DownloadLeaseHandle(playbackHoldSourceID: sourceID) { await count.increment() }
        #expect(screen.holdSourceID == sourceID)

        let holder = try #require(screen.transfer())
        #expect(holder.holdSourceID == sourceID)
        await screen.release()
        #expect(await count.value == 0, "Der übergebene Besitz gibt nicht mehr frei.")

        await holder.release()
        await holder.release()
        #expect(await count.value == 1)
        #expect(DownloadLeaseHandle(downloadID: UUID()) {}.holdSourceID == nil)
    }

    @Test func theHandleKnowsWhatItHolds() {
        let downloadID = UUID()
        #expect(DownloadLeaseHandle(downloadID: downloadID) {}.downloadID == downloadID)
    }

    @Test func ownershipCanMoveFromScreenToPiPAndBackRepeatedly() async throws {
        let count = Counter()
        let screen = DownloadLeaseHandle(downloadID: UUID()) { await count.increment() }

        let pictureInPicture = try #require(screen.transfer())
        let restoredScreen = try #require(pictureInPicture.transfer())
        let detachedAgain = try #require(restoredScreen.transfer())

        await screen.release()
        await pictureInPicture.release()
        await restoredScreen.release()
        #expect(await count.value == 0)

        await detachedAgain.release()
        await detachedAgain.release()
        #expect(await count.value == 1)
    }

    @Test func aTransferredHandleCannotTransferOrReleaseAgain() async throws {
        let count = Counter()
        let original = DownloadLeaseHandle(downloadID: UUID()) { await count.increment() }
        let currentOwner = try #require(original.transfer())

        #expect(original.transfer() == nil)
        await original.release()
        #expect(await count.value == 0)

        await currentOwner.release()
        #expect(currentOwner.transfer() == nil)
        #expect(await count.value == 1)
    }

    @Test func releaseAndTransferCannotBothWin() async {
        for _ in 0..<100 {
            let count = Counter()
            let handle = DownloadLeaseHandle(downloadID: UUID()) { await count.increment() }

            let releaseTask = Task.detached { await handle.release() }
            let transferTask = Task.detached { handle.transfer() }
            let transferred = await transferTask.value
            await releaseTask.value

            let releasesBeforeFinalOwner = await count.value
            #expect((transferred == nil) == (releasesBeforeFinalOwner == 1))
            await transferred?.release()
            #expect(await count.value == 1)
        }
    }

    @Test func removalStaysBlockedAcrossTransfersUntilTheFinalOwnerReleases() async throws {
        let harness = try DownloadHarness()
        let row = try await completedDownload(in: harness)
        guard case .acquired = await harness.coordinator.acquirePlaybackLease(id: row.id) else {
            Issue.record("Der Playback-Lease muss erworben werden können.")
            return
        }

        let screen = DownloadLeaseHandle(downloadID: row.id) {
            await harness.coordinator.releasePlaybackLease(id: row.id)
        }
        let pictureInPicture = try #require(screen.transfer())
        let restoredScreen = try #require(pictureInPicture.transfer())
        let detachedAgain = try #require(restoredScreen.transfer())

        await screen.release()
        await pictureInPicture.release()
        await restoredScreen.release()
        #expect(await harness.coordinator.remove(id: row.id) == .rejectedPlaybackActive)

        await detachedAgain.release()
        #expect(await harness.coordinator.remove(id: row.id) == .done)
    }

    /// Der gezählte Lease des Coordinators, gegen den der Handle-Vertrag steht.
    @Test func theCoordinatorCountsAcquisitionsAndRefusesRemovalWhileHeld() async throws {
        let harness = try DownloadHarness()
        let row = try await completedDownload(in: harness)

        // Zwei Erwerbe, wie bei zwei überlappenden Läufen.
        guard case .acquired = await harness.coordinator.acquirePlaybackLease(id: row.id),
              case .acquired = await harness.coordinator.acquirePlaybackLease(id: row.id) else {
            Issue.record("Beide Erwerbe müssen gelingen.")
            return
        }

        #expect(await harness.coordinator.remove(id: row.id) == .rejectedPlaybackActive)
        await harness.coordinator.releasePlaybackLease(id: row.id)
        // Nach EINER Freigabe hält der zweite Lauf weiterhin — löschen bleibt abgelehnt.
        #expect(await harness.coordinator.remove(id: row.id) == .rejectedPlaybackActive)
        await harness.coordinator.releasePlaybackLease(id: row.id)
        #expect(await harness.coordinator.remove(id: row.id) == .done)
    }

    private func completedDownload(in harness: DownloadHarness) async throws -> DownloadSnapshot {
        let row = try await harness.enqueue()
        let attempt = UUID()
        try await harness.registry.apply(.claimed(attemptID: attempt), to: row.id)
        try await harness.registry.apply(
            .taskStarted(attemptID: attempt, expectedByteCount: nil), to: row.id
        )
        try await harness.registry.apply(
            .fileStaged(attemptID: attempt, containerExtension: "mp4"), to: row.id
        )
        try harness.stage(attempt, byteCount: 512)
        _ = await harness.coordinator.finishStorage(
            try #require(try await harness.snapshot(row.id))
        )
        #expect(try await harness.snapshot(row.id)?.status == .completed)
        return row
    }
}

/// Zählt Freigaben über Aktor-Grenzen hinweg.
private actor Counter {
    private(set) var value = 0
    func increment() { value += 1 }
}
