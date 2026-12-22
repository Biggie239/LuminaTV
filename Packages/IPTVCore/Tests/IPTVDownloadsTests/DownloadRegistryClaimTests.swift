import Foundation
import Testing
import SwiftData
import IPTVModels
@testable import IPTVSync
@testable import IPTVDownloads

/// Die Zuteilung eines Transfer-Platzes (`DownloadRegistry.claimNextRunnable`): welche wartende
/// Zeile den einen freien Platz bekommt, wann `preparing`/`downloading`/`finishing` ihn blockieren
/// und wie eine Zeile ohne Quelle oder ohne Versuchskennung dabei behandelt wird.
/// Testhilfe: Der Claim liefert seit B-679 ② einen typisierten Ausgang statt eines stummen
/// `DownloadSnapshot?`. Diese beiden Zugriffe halten die bestehenden Prüfungen lesbar, ohne der
/// Produktionsschnittstelle etwas anzuhängen, das nur Tests brauchen.
extension DownloadClaimOutcome {
    var claimedRow: DownloadSnapshot? {
        if case let .claimed(row) = self { return row }
        return nil
    }

    var idleReason: DownloadQueueIdleReason? {
        if case let .idle(reason, _) = self { return reason }
        return nil
    }

    var idleShape: DownloadQueueIdleShape? {
        if case let .idle(_, shape) = self { return shape }
        return nil
    }
}

@Suite struct DownloadRegistryClaimTests {

    private func makeQueued(
        _ registry: DownloadRegistry, streamID: String = "movie-1", allowsCellular: Bool = false
    ) async throws -> DownloadSnapshot {
        try await registry.enqueue(
            streamID: streamID, sourceID: UUID(), kind: .vod, displayTitle: "Film",
            allowsCellular: allowsCellular
        )
    }

    @Test func theOldestQueuedRowIsClaimedAndMintsAnAttempt() async throws {
        // `enqueue` setzt `createdAt` nicht steuerbar (immer `.now`); für die Reihenfolge werden
        // die Zeilen deshalb direkt im ModelContext angelegt — ausnahmsweise, nur um die
        // Erstellungszeit deterministisch statt von der Systemuhr-Auflösung abhängig zu machen.
        // Die Registry entsteht erst DANACH auf demselben Container, liest die Zeilen also frisch
        // aus dem Store statt aus einem fremden Kontext-Cache.
        let container = try makeDownloadContainer()
        let context = ModelContext(container)
        let older = insertOfflineDownload(
            in: context, streamID: "movie-older", displayTitle: "Älterer Film",
            createdAt: Date(timeIntervalSince1970: 100)
        )
        _ = insertOfflineDownload(
            in: context, streamID: "movie-newer", displayTitle: "Neuerer Film",
            createdAt: Date(timeIntervalSince1970: 200)
        )
        try context.save()
        let registry = DownloadRegistry(modelContainer: container)

        let claimed = try await registry.claimNextRunnable(networkClass: .unrestricted).claimedRow

        let row = try #require(claimed)
        #expect(row.id == older.id)
        #expect(row.status == .preparing)
        #expect(row.currentAttemptID != nil)
    }

    @Test func noClaimWhileAnotherRowIsPreparingOrDownloading() async throws {
        let registry = DownloadRegistry(modelContainer: try makeDownloadContainer())
        _ = try await makeQueued(registry, streamID: "movie-1")
        let second = try await makeQueued(registry, streamID: "movie-2")

        let firstClaim = try #require(try await registry.claimNextRunnable(networkClass: .unrestricted).claimedRow)
        #expect(firstClaim.status == .preparing)
        // Ein Transfer-Platz — die zweite Zeile wartet weiter.
        #expect(try await registry.claimNextRunnable(networkClass: .unrestricted).claimedRow == nil)

        // Auch in `downloading` bleibt der Platz belegt.
        let attempt = try #require(firstClaim.currentAttemptID)
        _ = try await registry.apply(
            .taskStarted(attemptID: attempt, expectedByteCount: nil), to: firstClaim.id
        )
        #expect(try await registry.download(id: firstClaim.id)?.status == .downloading)
        #expect(try await registry.claimNextRunnable(networkClass: .unrestricted).claimedRow == nil)
        #expect(try await registry.download(id: second.id)?.status == .queued)
    }

    @Test func aFinishingRowDoesNotBlockTheClaim() async throws {
        // `finishing` hält keinen Netztransfer, nur Plattenarbeit — es gibt weiterhin genau einen
        // Transfer-Platz, den eine wartende Zeile jetzt bekommen darf.
        let registry = DownloadRegistry(modelContainer: try makeDownloadContainer())
        let first = try await makeQueued(registry, streamID: "movie-1")
        let claimedFirst = try #require(try await registry.claimNextRunnable(networkClass: .unrestricted).claimedRow)
        let attempt = try #require(claimedFirst.currentAttemptID)
        _ = try await registry.apply(
            .fileStaged(attemptID: attempt, containerExtension: "mp4"), to: first.id
        )
        #expect(try await registry.download(id: first.id)?.status == .finishing)

        let second = try await makeQueued(registry, streamID: "movie-2")
        let claimedSecond = try await registry.claimNextRunnable(networkClass: .unrestricted).claimedRow

        #expect(claimedSecond?.id == second.id)
        #expect(claimedSecond?.status == .preparing)
    }

    @Test func aWiFiOnlyRowIsNotClaimedOnAnExpensivePath() async throws {
        let registry = DownloadRegistry(modelContainer: try makeDownloadContainer())
        let queued = try await makeQueued(registry, allowsCellular: false)

        let claimed = try await registry.claimNextRunnable(networkClass: .expensive).claimedRow

        #expect(claimed == nil)
        #expect(try await registry.download(id: queued.id)?.status == .queued)
    }

    @Test func aQueuedRowWithoutASourceFailsInsteadOfBeingClaimed() async throws {
        // Produktiv unerreichbar: `enqueue` verlangt zwingend eine `sourceID` und setzt sie immer
        // (`sourceID: UUID` im Initialisierer). Diese Zeile bildet trotzdem den defensiven Pfad in
        // `oldestRunnable` ab — eine Zeile ohne Quelle scheitert sichtbar, statt bei jedem Anlauf
        // erneut geprüft zu werden. Deshalb wird sie hier ausnahmsweise direkt im ModelContext
        // angelegt und `sourceID` nachträglich auf `nil` gesetzt (das Feld ist optional-`var`).
        let container = try makeDownloadContainer()
        let context = ModelContext(container)
        let media = insertOfflineDownload(in: context, streamID: "movie-1", sourceID: nil)
        try context.save()
        let registry = DownloadRegistry(modelContainer: container)

        let claimed = try await registry.claimNextRunnable(networkClass: .unrestricted).claimedRow

        #expect(claimed == nil)
        let stored = try #require(await registry.download(id: media.id))
        #expect(stored.status == .failed)
        #expect(stored.failureReason == .sourceUnavailable)
    }

    @Test func downloadByAttemptIDFindsExactlyTheCarryingRow() async throws {
        // Belegt nebenbei, dass das `#Predicate` auf der optionalen `currentAttemptID` tatsächlich
        // funktioniert (Risiko aus dem Implementierungsplan) — nicht nur, dass irgendeine Zeile
        // zurückkommt, sondern genau die, die den Versuch trägt.
        let registry = DownloadRegistry(modelContainer: try makeDownloadContainer())
        let first = try await makeQueued(registry, streamID: "movie-1")
        let second = try await makeQueued(registry, streamID: "movie-2")
        let claimed = try #require(try await registry.claimNextRunnable(networkClass: .unrestricted).claimedRow)
        let attempt = try #require(claimed.currentAttemptID)
        let untouchedID = claimed.id == first.id ? second.id : first.id

        let found = try await registry.download(attemptID: attempt)

        #expect(found?.id == claimed.id)
        #expect(try await registry.download(id: untouchedID)?.status == .queued)
        #expect(try await registry.download(attemptID: UUID()) == nil)
    }
}
