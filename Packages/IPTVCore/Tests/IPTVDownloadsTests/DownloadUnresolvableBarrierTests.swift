import Foundation
import Testing
import IPTVModels
@testable import IPTVSync
@testable import IPTVDownloads

/// Sperren, deren Auflösung nie eintreffen kann.
///
/// Beide Fälle enden ohne die Abhilfe hier gleich: Ein Versuch, auf dessen Rückmeldung niemand
/// mehr warten kann, bleibt stehen, hält den einen Transfer-Platz und legt damit die gesamte
/// Warteschlange bis zum nächsten Kaltstart still.
///
/// Eigene Suite und nicht `DownloadUnifiedRegistryTests`: Deren Typrumpf liegt bereits über der
/// SwiftLint-Grenze, und ein weiterer Fall dort verschlechterte einen bestehenden Befund.
@Suite struct DownloadUnresolvableBarrierTests {
    @Test("Ein bereits fertiger Konkurrent wird nach dem Sieg verworfen statt barrikadiert")
    func finishedCompetitorIsDiscardedInsteadOfBarricadedAfterStorage() async throws {
        let registry = DownloadRegistry(modelContainer: try makeDownloadContainer())
        let row = try await registry.enqueue(
            streamID: "movie-finished-competitor", sourceID: UUID(),
            kind: .vod, displayTitle: "Film"
        )
        let loser = UUID()
        _ = try await registry.apply(.claimed(attemptID: loser), to: row.id)
        _ = try await registry.apply(.reconciledTaskMissing(attemptID: loser), to: row.id)
        let winner = try #require(
            try await registry.claimNextRunnable(networkClass: .unrestricted)
                .claimedRow?.currentAttemptID
        )
        _ = try await registry.apply(
            .fileStaged(attemptID: winner, containerExtension: "mp4"), to: row.id
        )
        _ = try await registry.apply(
            .fileStaged(attemptID: loser, containerExtension: "mp4"), to: row.id
        )

        let stored = try await registry.apply(
            .stored(attemptID: winner, byteCount: 4_000), to: row.id
        )

        #expect(stored.accepted)
        #expect(stored.snapshot?.status == .completed)
        #expect(stored.snapshot?.currentAttemptID == winner)
        #expect(stored.snapshot?.retainedAttemptIDs.isEmpty == true)
        #expect(stored.attemptIDsToCancel.isEmpty)
        #expect(stored.stagedAttemptIDsToRemove.contains(loser))

        // Der eigentliche Schaden ist der Transfer-Platz: Ein Abbruchbefehl an einen Versuch ohne
        // Systemauftrag bliebe unbeantwortet und hielte die ganze Warteschlange bis zum Kaltstart.
        let next = try await registry.enqueue(
            streamID: "movie-next-in-line", sourceID: UUID(), kind: .vod, displayTitle: "Zweiter"
        )
        let claimed = try await registry.claimNextRunnable(networkClass: .unrestricted)
        #expect(claimed.claimedRow?.id == next.id)
    }

    @Test("Ein schlafender Altversuch wird nach dem Sieg verworfen statt zur Barriere gemacht")
    func dormantCompetitorIsDiscardedAfterStorage() async throws {
        let registry = DownloadRegistry(modelContainer: try makeDownloadContainer())
        let row = try await registry.enqueue(
            streamID: "movie-dormant-competitor", sourceID: UUID(),
            kind: .vod, displayTitle: "Film"
        )
        let dormant = UUID()
        _ = try await registry.apply(.claimed(attemptID: dormant), to: row.id)
        // Der Startabgleich hat den Auftrag dieses Versuchs als fehlend belegt; er wartet nur noch
        // auf eine möglicherweise nachgereichte Meldung.
        _ = try await registry.apply(.reconciledTaskMissing(attemptID: dormant), to: row.id)
        let winner = try #require(
            try await registry.claimNextRunnable(networkClass: .unrestricted)
                .claimedRow?.currentAttemptID
        )
        _ = try await registry.apply(
            .fileStaged(attemptID: winner, containerExtension: "mp4"), to: row.id
        )

        let stored = try await registry.apply(
            .stored(attemptID: winner, byteCount: 4_000), to: row.id
        )

        #expect(stored.snapshot?.status == .completed)
        #expect(stored.snapshot?.retainedAttemptIDs.isEmpty == true)
        #expect(stored.attemptIDsToCancel.isEmpty)
        #expect(stored.stagedAttemptIDsToRemove.contains(dormant))

        let next = try await registry.enqueue(
            streamID: "movie-after-storage", sourceID: UUID(), kind: .vod, displayTitle: "Zweiter"
        )
        let claimed = try await registry.claimNextRunnable(networkClass: .unrestricted)
        #expect(claimed.claimedRow?.id == next.id)
    }

    @Test("Ein Abbruch prallt an der Abschlussphase ab, statt eine fertige Datei zu stranden")
    func cancelIsRejectedWhileTheRowIsFinishing() async throws {
        let registry = DownloadRegistry(modelContainer: try makeDownloadContainer())
        let row = try await registry.enqueue(
            streamID: "movie-cancel-while-finishing", sourceID: UUID(),
            kind: .vod, displayTitle: "Film"
        )
        let fallback = UUID()
        _ = try await registry.apply(.claimed(attemptID: fallback), to: row.id)
        _ = try await registry.apply(.reconciledTaskMissing(attemptID: fallback), to: row.id)
        let candidate = try #require(
            try await registry.claimNextRunnable(networkClass: .unrestricted)
                .claimedRow?.currentAttemptID
        )
        _ = try await registry.apply(
            .fileStaged(attemptID: candidate, containerExtension: "mp4"), to: row.id
        )
        // Beide Versuche haben jetzt eine vollständige Datei; sie bilden die Rückfallkette.
        _ = try await registry.apply(
            .fileStaged(attemptID: fallback, containerExtension: "mp4"), to: row.id
        )

        let cancelled = try await registry.apply(.userRequestedCancel, to: row.id)

        #expect(cancelled.accepted == false)
        #expect(cancelled.rejection == .notApplicable)
        #expect(cancelled.snapshot?.status == .finishing)
        #expect(cancelled.snapshot?.currentAttemptID == candidate)

        // Die Zeile findet ihr Ende auf dem normalen Weg — nichts bleibt für den Kaltstart liegen.
        let stored = try await registry.apply(
            .stored(attemptID: candidate, byteCount: 4_000), to: row.id
        )

        #expect(stored.snapshot?.status == .completed)
        #expect(stored.snapshot?.retainedAttemptIDs.isEmpty == true)
        #expect(stored.stagedAttemptIDsToRemove.contains(fallback))

        let next = try await registry.enqueue(
            streamID: "movie-after-finishing", sourceID: UUID(), kind: .vod, displayTitle: "Zweiter"
        )
        let claimed = try await registry.claimNextRunnable(networkClass: .unrestricted)
        #expect(claimed.claimedRow?.id == next.id)
    }

    @Test("Ein schlafender Altversuch wird beim Loeschen verworfen statt zur Barriere gemacht")
    func dormantRetainedAttemptIsDiscardedOnRemoval() async throws {
        let registry = DownloadRegistry(modelContainer: try makeDownloadContainer())
        let row = try await registry.enqueue(
            streamID: "movie-dormant-retained", sourceID: UUID(),
            kind: .vod, displayTitle: "Film"
        )
        let candidate = UUID()
        _ = try await registry.apply(.claimed(attemptID: candidate), to: row.id)
        _ = try await registry.apply(.reconciledTaskMissing(attemptID: candidate), to: row.id)
        let dormant = try #require(
            try await registry.claimNextRunnable(networkClass: .unrestricted)
                .claimedRow?.currentAttemptID
        )
        _ = try await registry.apply(
            .taskStarted(attemptID: dormant, expectedByteCount: 4_000), to: row.id
        )
        // Der Abgleich hat den Systemauftrag dieses Versuchs bereits als fehlend belegt.
        _ = try await registry.apply(.reconciledTaskMissing(attemptID: dormant), to: row.id)
        // Die späte Datei des anderen Versuchs macht ihn zum Kandidaten; der schlafende Versuch
        // rutscht damit in die Nebenrolle.
        let staged = try await registry.apply(
            .fileStaged(attemptID: candidate, containerExtension: "mp4"), to: row.id
        )
        #expect(staged.snapshot?.currentAttemptID == candidate)
        #expect(staged.snapshot?.retainedAttemptIDs == [dormant])

        guard case let .removalIntentStored(intent) = try await registry.requestRemoval(id: row.id)
        else {
            Issue.record("Die Löschabsicht wurde nicht gespeichert.")
            return
        }

        #expect(intent.snapshot?.retainedAttemptIDs.isEmpty == true)
        #expect(intent.attemptIDsToCancel.isEmpty)
        #expect(intent.stagedAttemptIDsToRemove.contains(dormant))

        // Der Kandidat gibt sein Terminalereignis ab; danach darf nichts mehr an der Zeile hängen.
        _ = try await registry.apply(.stored(attemptID: candidate, byteCount: 4_000), to: row.id)
        #expect(try await registry.download(id: row.id) == nil)

        let next = try await registry.enqueue(
            streamID: "movie-after-removal", sourceID: UUID(), kind: .vod, displayTitle: "Zweiter"
        )
        let claimed = try await registry.claimNextRunnable(networkClass: .unrestricted)
        #expect(claimed.claimedRow?.id == next.id)
    }
}
