import Foundation
import Testing
import SwiftData
import IPTVModels
@testable import IPTVSync
@testable import IPTVDownloads

/// Die eine Tür (B-624-Neuentwurf): Hier wird geprüft, dass die Übergangstabelle tatsächlich
/// durchgesetzt wird und dass jede Änderung ihre konkreten Dateiaufträge korrekt meldet.
@Suite struct DownloadRegistryTests {

    private func makeQueued(
        _ registry: DownloadRegistry, streamID: String = "movie-1", allowsCellular: Bool = false
    ) async throws -> DownloadSnapshot {
        try await registry.enqueue(
            streamID: streamID, sourceID: UUID(), kind: .vod, displayTitle: "Film",
            allowsCellular: allowsCellular
        )
    }

    // MARK: - Anlegen

    @Test func enqueueIsIdempotentForTheSameIdentity() async throws {
        let registry = DownloadRegistry(modelContainer: try makeDownloadContainer())
        let sourceID = UUID()
        let first = try await registry.enqueue(
            streamID: "movie-1", sourceID: sourceID, kind: .vod, displayTitle: "Film"
        )
        let second = try await registry.enqueue(
            streamID: "movie-1", sourceID: sourceID, kind: .vod, displayTitle: "Anderer Titel"
        )

        #expect(second.id == first.id)
        #expect(try await registry.all().count == 1)
    }

    /// B-695: Das Anbieterbild wird beim Anlegen festgehalten — und ein zweiter Tap auf
    /// „Herunterladen" überschreibt es NICHT. Der Schnappschuss gehört dem Anlege-Moment seiner
    /// Zeile; ihn später zu ersetzen wäre eine stille Änderung an einem bestehenden Download.
    @Test func enqueueKeepsTheArtworkOfTheOriginalRow() async throws {
        let registry = DownloadRegistry(modelContainer: try makeDownloadContainer())
        let sourceID = UUID()
        let first = try await registry.enqueue(
            streamID: "movie-1", sourceID: sourceID, kind: .vod, displayTitle: "Film",
            providerArtworkURL: "https://example.test/erstes.jpg"
        )
        let second = try await registry.enqueue(
            streamID: "movie-1", sourceID: sourceID, kind: .vod, displayTitle: "Film",
            providerArtworkURL: "https://example.test/zweites.jpg"
        )

        #expect(first.providerArtworkURL == "https://example.test/erstes.jpg")
        #expect(second.providerArtworkURL == "https://example.test/erstes.jpg")
    }

    /// Bestandszeilen und Anbieter ohne Bild tragen `nil` — und `nil` heißt „unbekannt", nicht
    /// „kein Bild". Genau daran hängt, ob die Anzeige noch den Katalog fragt.
    @Test func artworkStaysNilWhenNoneWasGiven() async throws {
        let registry = DownloadRegistry(modelContainer: try makeDownloadContainer())
        let snapshot = try await registry.enqueue(
            streamID: "movie-2", sourceID: UUID(), kind: .vod, displayTitle: "Film"
        )

        #expect(snapshot.providerArtworkURL == nil)
    }

    @Test func aRotatedTokenCreatesASecondEntry() async throws {
        // Bewusst so (Nutzerentscheid 2026-08-03): Die Wiedererkennung läuft allein über die
        // exakte Kennung. Der Zweitschlüssel würde bei Playlists, deren Query die Auswahl trägt,
        // zwei verschiedene Titel zusammenwerfen — ein doppelter Download ist das kleinere Übel.
        let registry = DownloadRegistry(modelContainer: try makeDownloadContainer())
        let sourceID = UUID()
        let first = try await registry.enqueue(
            streamID: "digest-alt", sourceID: sourceID, kind: .vod, displayTitle: "Film",
            normalizedStreamKey: "stabil"
        )
        let second = try await registry.enqueue(
            streamID: "digest-neu", sourceID: sourceID, kind: .vod, displayTitle: "Film",
            normalizedStreamKey: "stabil"
        )

        #expect(second.id != first.id)
        #expect(try await registry.all().count == 2)
    }

    @Test func aSecondCellularConfirmationPromotesAWaitingRow() async throws {
        let registry = DownloadRegistry(modelContainer: try makeDownloadContainer())
        let sourceID = UUID()
        let first = try await registry.enqueue(
            streamID: "movie-1", sourceID: sourceID, kind: .vod, displayTitle: "Film"
        )
        let promoted = try await registry.enqueue(
            streamID: "movie-1", sourceID: sourceID, kind: .vod, displayTitle: "Film",
            allowsCellular: true
        )

        #expect(promoted.id == first.id)
        #expect(promoted.allowsCellular)
    }

    // MARK: - Die Tür setzt die Tabelle durch

    @Test func aStaleAttemptIsRejectedAndChangesNothing() async throws {
        let registry = DownloadRegistry(modelContainer: try makeDownloadContainer())
        let queued = try await makeQueued(registry)
        let attempt = UUID()
        _ = try await registry.apply(.claimed(attemptID: attempt), to: queued.id)
        _ = try await registry.apply(
            .taskStarted(attemptID: attempt, expectedByteCount: 900), to: queued.id
        )
        // Der Nutzer bricht ab; die Zeile behält den Versuch bis zur Terminalmeldung.
        _ = try await registry.apply(.userRequestedCancel, to: queued.id)

        let late = try await registry.apply(
            .progressed(attemptID: attempt, byteCount: 500, expectedByteCount: 900), to: queued.id
        )

        #expect(late.accepted == false)
        #expect(late.rejection == .notApplicable)
        let stored = try #require(await registry.download(id: queued.id))
        #expect(stored.status == .cancelling)
        #expect(stored.byteCount == 0)
        #expect(stored.currentAttemptID == attempt)
    }

    @Test func aReplacementAttemptIsNotHitByTheOldOne() async throws {
        // Abbruch und sofortiger neuer Versuch: Die verspätete Meldung des ALTEN Auftrags darf
        // den neuen nicht anfassen.
        let registry = DownloadRegistry(modelContainer: try makeDownloadContainer())
        let queued = try await makeQueued(registry)
        let old = UUID()
        _ = try await registry.apply(.claimed(attemptID: old), to: queued.id)
        _ = try await registry.apply(.taskStarted(attemptID: old, expectedByteCount: 100), to: queued.id)
        _ = try await registry.apply(.userRequestedCancel, to: queued.id)
        _ = try await registry.apply(.taskCancelled(attemptID: old), to: queued.id)
        _ = try await registry.apply(.userRequestedRetry, to: queued.id)
        let new = UUID()
        _ = try await registry.apply(.claimed(attemptID: new), to: queued.id)
        _ = try await registry.apply(.taskStarted(attemptID: new, expectedByteCount: 100), to: queued.id)

        let staleFailure = try await registry.apply(
            .transferFailed(attemptID: old, reason: .transferFailed), to: queued.id
        )
        let staleFinish = try await registry.apply(
            .stored(attemptID: old, byteCount: 100), to: queued.id
        )

        #expect(staleFailure.rejection == .staleAttempt)
        #expect(staleFinish.rejection == .staleAttempt)
        let stored = try #require(await registry.download(id: queued.id))
        #expect(stored.status == .downloading)
        #expect(stored.currentAttemptID == new)
        #expect(stored.relativeFilePath == nil)
    }

    @Test func progressGoesThroughTheSameDoorAndIsBound() async throws {
        // Im Vorgängerentwurf war der Fortschritt die eine Stelle, die NICHT an den Versuch
        // gebunden war — nach 28 Runden immer noch. Hier kann sie es gar nicht sein.
        let registry = DownloadRegistry(modelContainer: try makeDownloadContainer())
        let queued = try await makeQueued(registry)
        let attempt = UUID()
        _ = try await registry.apply(.claimed(attemptID: attempt), to: queued.id)
        _ = try await registry.apply(.taskStarted(attemptID: attempt, expectedByteCount: 900), to: queued.id)

        let accepted = try await registry.apply(
            .progressed(attemptID: attempt, byteCount: 400, expectedByteCount: 900), to: queued.id
        )
        let foreign = try await registry.apply(
            .progressed(attemptID: UUID(), byteCount: 800, expectedByteCount: 900), to: queued.id
        )

        #expect(accepted.accepted)
        #expect(foreign.rejection == .staleAttempt)
        let stored = try #require(await registry.download(id: queued.id))
        #expect(stored.byteCount == 400)
    }

    // MARK: - Erneut versuchen

    @Test func retryKeepsTheCellularConsentAndTheKnownSize() async throws {
        let registry = DownloadRegistry(modelContainer: try makeDownloadContainer())
        let queued = try await makeQueued(registry, allowsCellular: true)
        let attempt = UUID()
        _ = try await registry.apply(.claimed(attemptID: attempt), to: queued.id)
        _ = try await registry.apply(
            .taskStarted(attemptID: attempt, expectedByteCount: 500_000_000), to: queued.id
        )
        _ = try await registry.apply(
            .progressed(attemptID: attempt, byteCount: 1_000, expectedByteCount: 500_000_000),
            to: queued.id
        )
        _ = try await registry.apply(
            .transferFailed(attemptID: attempt, reason: .networkUnavailable), to: queued.id
        )

        _ = try await registry.apply(.userRequestedRetry, to: queued.id)

        let stored = try #require(await registry.download(id: queued.id))
        #expect(stored.status == .queued)
        #expect(stored.allowsCellular)
        #expect(stored.expectedByteCount == 500_000_000)
        #expect(stored.byteCount == 0)
        #expect(stored.failureReason == nil)
    }

    @Test func preemptionDropsProgressItCannotResume() async throws {
        // Verdrängung bricht den Systemauftrag ab, und Fortsetzungsdaten werden bewusst nicht
        // aufbewahrt. Bliebe der Zähler stehen, zeigte die wartende Zeile — und der Beginn ihres
        // Ersatzversuchs — einen Fortschritt, den es nicht mehr gibt.
        let registry = DownloadRegistry(modelContainer: try makeDownloadContainer())
        let queued = try await makeQueued(registry, allowsCellular: true)
        let attempt = UUID()
        _ = try await registry.apply(.claimed(attemptID: attempt), to: queued.id)
        _ = try await registry.apply(
            .taskStarted(attemptID: attempt, expectedByteCount: 900), to: queued.id
        )
        _ = try await registry.apply(
            .progressed(attemptID: attempt, byteCount: 400, expectedByteCount: 900), to: queued.id
        )

        _ = try await registry.apply(.preempted(attemptID: attempt), to: queued.id)

        let stored = try #require(await registry.download(id: queued.id))
        #expect(stored.status == .queued)
        #expect(stored.byteCount == 0)
        #expect(stored.currentAttemptID != nil)
        // Was der Nutzer beantwortet und der Anbieter zugesagt hat, überlebt die Verdrängung.
        #expect(stored.allowsCellular)
        #expect(stored.expectedByteCount == 900)
    }

    // MARK: - Veraltete Beobachtungen über einen ersetzten Versuch

    @Test func staleControlEventsCannotDisturbTheReplacementAttempt() async throws {
        // Nutzer-Absichten umgehen die Ereigniskette bewusst — sie meinen die Zeile als Ganzes.
        // Dadurch kann eine Beobachtung über Versuch A erst ankommen, wenn längst B läuft. Nicht
        // nur Transfermeldungen: auch Verdrängung und Startabgleich.
        let registry = DownloadRegistry(modelContainer: try makeDownloadContainer())
        let queued = try await makeQueued(registry)
        let old = UUID()
        _ = try await registry.apply(.claimed(attemptID: old), to: queued.id)
        _ = try await registry.apply(.taskStarted(attemptID: old, expectedByteCount: 100), to: queued.id)
        _ = try await registry.apply(.userRequestedCancel, to: queued.id)
        _ = try await registry.apply(.taskCancelled(attemptID: old), to: queued.id)
        _ = try await registry.apply(.userRequestedRetry, to: queued.id)
        let new = UUID()
        _ = try await registry.apply(.claimed(attemptID: new), to: queued.id)
        _ = try await registry.apply(.taskStarted(attemptID: new, expectedByteCount: 100), to: queued.id)

        for stale: DownloadEvent in [
            .preempted(attemptID: old),
            .reconciledTaskMissing(attemptID: old),
            .reconciledStagedFilePresent(attemptID: old),
            .reconciledStagedFileMissing(attemptID: old)
        ] {
            #expect(try await registry.apply(stale, to: queued.id).rejection == .staleAttempt)
        }

        // Der neue Versuch läuft unbeeindruckt weiter — sein Systemauftrag ist noch am Werk.
        #expect(try await registry.apply(
            .progressed(attemptID: new, byteCount: 50, expectedByteCount: 100), to: queued.id
        ).accepted)
        let stored = try #require(await registry.download(id: queued.id))
        #expect(stored.status == .downloading)
        #expect(stored.currentAttemptID == new)
    }

    @Test func anUnknownRowIsRejectedWithoutCrashing() async throws {
        let registry = DownloadRegistry(modelContainer: try makeDownloadContainer())
        let result = try await registry.apply(.userRequestedCancel, to: UUID())
        #expect(result.accepted == false)
        #expect(result.snapshot == nil)
    }

    // MARK: - Löschen ist der zweite Weg aus einer Zeile heraus

    @Test func aRowWithAnAttemptInFlightCannotBeRemoved() async throws {
        // Sonst überlebte der Systemauftrag seine Zeile: Seine Meldungen fänden danach nicht
        // einmal mehr jemanden vor, an dem sie scheitern könnten.
        let registry = DownloadRegistry(modelContainer: try makeDownloadContainer())
        let queued = try await makeQueued(registry)
        let attempt = UUID()

        _ = try await registry.apply(.claimed(attemptID: attempt), to: queued.id)
        #expect(try await registry.remove(id: queued.id).accepted == false)

        _ = try await registry.apply(.taskStarted(attemptID: attempt, expectedByteCount: 100), to: queued.id)
        #expect(try await registry.remove(id: queued.id).accepted == false)

        _ = try await registry.apply(
            .fileStaged(attemptID: attempt, containerExtension: "mp4"), to: queued.id
        )
        #expect(try await registry.remove(id: queued.id).accepted == false)

        // Die Zeile lebt unverändert weiter.
        #expect(try await registry.download(id: queued.id)?.status == .finishing)
    }

    @Test func removingACompletedRowReturnsItsFileInTheSameCall() async throws {
        let registry = DownloadRegistry(modelContainer: try makeDownloadContainer())
        let queued = try await makeQueued(registry)
        let attempt = UUID()
        let name = DownloadFileName(attemptID: attempt, containerExtension: "mp4")
        _ = try await registry.apply(.claimed(attemptID: attempt), to: queued.id)
        _ = try await registry.apply(.taskStarted(attemptID: attempt, expectedByteCount: 100), to: queued.id)
        _ = try await registry.apply(.fileStaged(attemptID: attempt, containerExtension: "mp4"), to: queued.id)
        _ = try await registry.apply(.stored(attemptID: attempt, byteCount: 100), to: queued.id)

        let removed = try await registry.remove(id: queued.id)

        #expect(removed.accepted)
        // Der Name kommt aus demselben Aufruf — zwischen Entscheidung und Löschung liegt nichts.
        #expect(removed.storedFilePathsToRemove == [name.value])
        #expect(try await registry.download(id: queued.id) == nil)
    }

    @Test func removingAWaitingRowOwesNothing() async throws {
        let registry = DownloadRegistry(modelContainer: try makeDownloadContainer())
        let queued = try await makeQueued(registry)

        let removed = try await registry.remove(id: queued.id)

        #expect(removed.accepted)
        #expect(removed.stagedAttemptIDsToRemove.isEmpty)
        #expect(removed.storedFilePathsToRemove.isEmpty)
        #expect(try await registry.all().isEmpty)
    }
}
