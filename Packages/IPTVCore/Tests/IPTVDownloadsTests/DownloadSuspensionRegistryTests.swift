import Foundation
import SwiftData
import Testing
import IPTVModels
@testable import IPTVSync
@testable import IPTVDownloads

/// `suspended` an der Schreibtür und im Claim (B-859): Nachbedingungen, Freigabe, Reihenfolge und
/// die Sperre für Geschwister einer fremd belegten Quelle.
///
/// **Namensliste dieser Datei** (Zusage, gegen die die Testanzahl gehalten wird):
/// 1. `aSuspendedAttemptKeepsItsIdentityAndItsBytesWhenResumable`
/// 2. `aSuspensionWithoutABlockStartsFromZero`
/// 3. `theReasonOnlyLivesInSuspendedAndPreempting`
/// 4. `aProviderCutWithoutARequestedSuspensionWaitsBecauseOfTheAccess`
/// 5. `theUserReleaseKeepsTheAttemptAndOnlyDropsTheReason`
/// 6. `anUnreleasedSuspendedRowIsNeverClaimed`
/// 7. `aReleasedRowIsClaimedFirstWithItsOwnAttempt`
/// 8. `siblingsOfAContendedSourceWaitButOtherSourcesRun`
/// 9. `releasingTheContendedRowLetsItsSiblingsFollow`
/// 10. `theNewFieldDefaultsToNilAndSurvivesASave`
/// 11. `aSuspendedRowIsNotRemovableWhileIdleOnly`
@Suite struct DownloadSuspensionRegistryTests {

    /// Bringt eine Zeile bis `downloading` mit Byte-Stand.
    private func running(
        _ registry: DownloadRegistry, sourceID: UUID = UUID(), streamID: String = "movie-1",
        bytes: Int64 = 5_000
    ) async throws -> (row: DownloadSnapshot, attempt: UUID) {
        let row = try await registry.enqueue(
            streamID: streamID, sourceID: sourceID, kind: .vod, displayTitle: "Film"
        )
        // Direkt über die Tür statt über den Claim: Der Claim nähme die älteste wartende Zeile.
        let attempt = UUID()
        _ = try await registry.apply(.claimed(attemptID: attempt), to: row.id)
        _ = try await registry.apply(.taskStarted(attemptID: attempt, expectedByteCount: 10_000), to: row.id)
        _ = try await registry.apply(
            .progressed(attemptID: attempt, byteCount: bytes, expectedByteCount: 10_000), to: row.id
        )
        return (row, attempt)
    }

    /// … und weiter bis `suspended` (zugangsbedingt).
    private func suspended(
        _ registry: DownloadRegistry, sourceID: UUID = UUID(), streamID: String = "movie-1",
        resumable: Bool = true
    ) async throws -> (row: DownloadSnapshot, attempt: UUID) {
        let (row, attempt) = try await running(registry, sourceID: sourceID, streamID: streamID)
        _ = try await registry.apply(
            .suspensionRequested(attemptID: attempt, reason: .accessContended), to: row.id
        )
        _ = try await registry.apply(
            .taskSuspended(attemptID: attempt, resumable: resumable), to: row.id
        )
        return (row, attempt)
    }

    @Test func aSuspendedAttemptKeepsItsIdentityAndItsBytesWhenResumable() async throws {
        let registry = DownloadRegistry(modelContainer: try makeDownloadContainer())
        let (row, attempt) = try await suspended(registry)

        let after = try #require(try await registry.download(id: row.id))
        #expect(after.status == .suspended)
        #expect(after.currentAttemptID == attempt)
        #expect(after.byteCount == 5_000)
        #expect(after.suspensionReason == .accessContended)
    }

    @Test func aSuspensionWithoutABlockStartsFromZero() async throws {
        let registry = DownloadRegistry(modelContainer: try makeDownloadContainer())
        let (row, attempt) = try await suspended(registry, resumable: false)

        let after = try #require(try await registry.download(id: row.id))
        #expect(after.status == .suspended)
        #expect(after.currentAttemptID == attempt)
        #expect(after.byteCount == 0, "Ohne Block darf die Zeile keinen Stand behaupten.")
    }

    @Test func theReasonOnlyLivesInSuspendedAndPreempting() async throws {
        let registry = DownloadRegistry(modelContainer: try makeDownloadContainer())
        let (row, attempt) = try await running(registry)
        #expect(try await registry.download(id: row.id)?.suspensionReason == nil)

        _ = try await registry.apply(
            .suspensionRequested(attemptID: attempt, reason: .accessContended), to: row.id
        )
        let preempting = try #require(try await registry.download(id: row.id))
        #expect(preempting.status == .preempting)
        #expect(preempting.suspensionReason == .accessContended)

        // Die Rücknahme führt zurück nach `downloading` — der Grund fällt.
        _ = try await registry.apply(.preemptionWithdrawn(attemptID: attempt), to: row.id)
        let withdrawn = try #require(try await registry.download(id: row.id))
        #expect(withdrawn.status == .downloading)
        #expect(withdrawn.suspensionReason == nil)

        // Und nach einer Fortsetzung ebenso.
        _ = try await registry.apply(
            .suspensionRequested(attemptID: attempt, reason: .accessContended), to: row.id
        )
        _ = try await registry.apply(.taskSuspended(attemptID: attempt, resumable: true), to: row.id)
        _ = try await registry.apply(.userRequestedRetry, to: row.id)
        _ = try await registry.apply(.resumeClaimed(attemptID: attempt), to: row.id)
        let resumed = try #require(try await registry.download(id: row.id))
        #expect(resumed.status == .preparing)
        #expect(resumed.suspensionReason == nil)
    }

    @Test func aProviderCutWithoutARequestedSuspensionWaitsBecauseOfTheAccess() async throws {
        let registry = DownloadRegistry(modelContainer: try makeDownloadContainer())
        let (row, attempt) = try await running(registry)

        _ = try await registry.apply(
            .transferContended(attemptID: attempt, resumable: false), to: row.id
        )

        let after = try #require(try await registry.download(id: row.id))
        // Eine Zeile ohne Grund gälte als freigegeben und liefe ohne Zutun wieder an.
        #expect(after.status == .suspended)
        #expect(after.suspensionReason == .accessContended)
        #expect(after.byteCount == 0)
        #expect(after.currentAttemptID == attempt)
    }

    @Test func theUserReleaseKeepsTheAttemptAndOnlyDropsTheReason() async throws {
        let registry = DownloadRegistry(modelContainer: try makeDownloadContainer())
        let (row, attempt) = try await suspended(registry)

        let result = try await registry.apply(.userRequestedRetry, to: row.id)

        #expect(result.accepted)
        let after = try #require(try await registry.download(id: row.id))
        #expect(after.status == .suspended)
        #expect(after.suspensionReason == nil)
        #expect(after.currentAttemptID == attempt, "Kein Ersatzversuch: Der Block hängt an der Kennung.")
        #expect(after.byteCount == 5_000)
        #expect(after.retainedAttemptIDs.isEmpty)
    }

    @Test func anUnreleasedSuspendedRowIsNeverClaimed() async throws {
        let registry = DownloadRegistry(modelContainer: try makeDownloadContainer())
        let (row, _) = try await suspended(registry)

        let outcome = try await registry.claimNextRunnable(networkClass: .unrestricted)

        #expect(outcome.claimedRow == nil)
        #expect(try await registry.download(id: row.id)?.status == .suspended)
    }

    @Test func aReleasedRowIsClaimedFirstWithItsOwnAttempt() async throws {
        let registry = DownloadRegistry(modelContainer: try makeDownloadContainer())
        // Eine ältere wartende Zeile einer anderen Quelle, die ohne Vorrang zuerst käme.
        _ = try await registry.enqueue(
            streamID: "older", sourceID: UUID(), kind: .vod, displayTitle: "Älter"
        )
        let (row, attempt) = try await suspended(registry, streamID: "movie-2")
        _ = try await registry.apply(.userRequestedRetry, to: row.id)

        let claimed = try #require(
            try await registry.claimNextRunnable(networkClass: .unrestricted).claimedRow
        )

        #expect(claimed.id == row.id)
        #expect(claimed.status == .preparing)
        #expect(claimed.currentAttemptID == attempt, "Fortsetzen prägt keine neue Kennung.")
        #expect(claimed.byteCount == 5_000)
    }

    @Test func siblingsOfAContendedSourceWaitButOtherSourcesRun() async throws {
        let registry = DownloadRegistry(modelContainer: try makeDownloadContainer())
        let contendedSource = UUID()
        let (waiting, _) = try await suspended(registry, sourceID: contendedSource, streamID: "a")
        let sibling = try await registry.enqueue(
            streamID: "b", sourceID: contendedSource, kind: .vod, displayTitle: "Geschwister"
        )
        let other = try await registry.enqueue(
            streamID: "c", sourceID: UUID(), kind: .vod, displayTitle: "Andere Quelle"
        )

        let claimed = try #require(
            try await registry.claimNextRunnable(networkClass: .unrestricted).claimedRow
        )

        #expect(claimed.id == other.id, "Die andere Quelle läuft ungestört weiter.")
        #expect(try await registry.download(id: sibling.id)?.status == .queued)
        #expect(try await registry.download(id: waiting.id)?.status == .suspended)
    }

    @Test func releasingTheContendedRowLetsItsSiblingsFollow() async throws {
        let registry = DownloadRegistry(modelContainer: try makeDownloadContainer())
        let contendedSource = UUID()
        let (waiting, attempt) = try await suspended(registry, sourceID: contendedSource, streamID: "a")
        let sibling = try await registry.enqueue(
            streamID: "b", sourceID: contendedSource, kind: .vod, displayTitle: "Geschwister"
        )
        _ = try await registry.apply(.userRequestedRetry, to: waiting.id)

        let first = try #require(
            try await registry.claimNextRunnable(networkClass: .unrestricted).claimedRow
        )
        #expect(first.id == waiting.id)
        #expect(first.currentAttemptID == attempt)
        // Der Platz ist belegt; das Geschwister wartet jetzt am Platz, nicht an der Sperre.
        let second = try await registry.claimNextRunnable(networkClass: .unrestricted)
        #expect(second.idleReason == .slotOccupied)
        #expect(try await registry.download(id: sibling.id)?.status == .queued)
    }

    @Test func theNewFieldDefaultsToNilAndSurvivesASave() throws {
        let container = try makeDownloadContainer()
        let context = ModelContext(container)
        let download = OfflineDownload(
            streamID: "s", sourceID: UUID(), kind: .vod, displayTitle: "Film"
        )
        let attempt = DownloadAttempt(downloadID: download.id, status: .suspended)
        #expect(attempt.suspensionReasonRawValue == nil)
        #expect(attempt.suspensionReason == nil)
        download.attempts = [attempt]
        download.currentAttemptID = attempt.attemptID
        context.insert(download)
        try context.save()

        attempt.suspensionReason = .ownPlayback
        try context.save()

        let fetched = try #require(try context.fetch(FetchDescriptor<DownloadAttempt>()).first)
        #expect(fetched.status == .suspended)
        #expect(fetched.suspensionReasonRawValue == DownloadSuspensionReason.ownPlayback.rawValue)
        // Ein unbekannter Rohwert (spätere Version) liest sich als „kein Grund" statt zu werfen.
        fetched.suspensionReasonRawValue = "someFutureReason"
        #expect(fetched.suspensionReason == nil)
    }

    @Test func aSuspendedRowIsNotRemovableWhileIdleOnly() async throws {
        let registry = DownloadRegistry(modelContainer: try makeDownloadContainer())
        let (row, _) = try await suspended(registry)

        // Die Aufräumhilfe für ruhende Zeilen darf eine wartende Fortsetzung nicht wegräumen …
        #expect(try await registry.removeIfIdle(id: row.id).accepted == false)
        // … die ausdrückliche Entfernung der Nutzerin dagegen schon: Es läuft nichts mehr.
        #expect(try await registry.remove(id: row.id).accepted)
        #expect(try await registry.download(id: row.id) == nil)
    }
}
