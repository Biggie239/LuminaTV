import Foundation
import IPTVModels
import Testing
@testable import IPTVSync
@testable import IPTVDownloads

@Suite struct DownloadRetryTraceTests {
    @Test func archiveKeepsOnlyTheThreeNewestTraces() {
        var archive = DownloadRetryTraceArchive()
        let rows = (0..<4).map { _ in UUID() }

        for index in rows.indices {
            archive.begin(
                traceID: UUID(), rowID: rows[index], status: .failed,
                failureReason: .transferFailed, startedAt: Date(timeIntervalSince1970: Double(index))
            )
        }

        #expect(archive.traces.map(\.rowID) == Array(rows.suffix(3)))
    }

    @Test func traceKeepsAtMostTwelveDifferentPhases() throws {
        let traceID = UUID()
        var archive = DownloadRetryTraceArchive()
        archive.begin(
            traceID: traceID, rowID: UUID(), status: .failed,
            failureReason: .transferFailed, startedAt: .now
        )

        for index in 0..<13 {
            archive.record(
                DownloadRetryTraceEvent(
                    traceID: traceID,
                    kind: .attemptStarted,
                    elapsedMilliseconds: index,
                    attemptID: UUID()
                )
            )
        }

        let trace = try #require(archive.traces.first)
        #expect(trace.events.count == 12)
        #expect(trace.events.allSatisfy { $0.kind == .attemptStarted })
        #expect(trace.events.last?.elapsedMilliseconds == 12)
    }

    @Test func recordingTheSamePhaseReplacesItsEarlierValue() throws {
        let traceID = UUID()
        var archive = DownloadRetryTraceArchive()
        archive.begin(
            traceID: traceID, rowID: UUID(), status: .failed,
            failureReason: .timedOut, startedAt: .now
        )

        archive.record(DownloadRetryTraceEvent(
            traceID: traceID, kind: .promptPrepared(.start), elapsedMilliseconds: 10
        ))
        archive.record(DownloadRetryTraceEvent(
            traceID: traceID, kind: .promptPrepared(.askForCellular), elapsedMilliseconds: 20
        ))

        let trace = try #require(archive.traces.first)
        #expect(trace.events.count == 2) // buttonTapped + promptPrepared
        #expect(trace.events.last?.kind == .promptPrepared(.askForCellular))
        #expect(trace.events.last?.elapsedMilliseconds == 20)
    }

    @Test func archiveRoundTripsWithoutFreeFormPayloads() throws {
        let traceID = UUID()
        let attemptID = UUID()
        var archive = DownloadRetryTraceArchive()
        archive.begin(
            traceID: traceID, rowID: UUID(), status: .interrupted,
            failureReason: .transferInterrupted, startedAt: .now
        )
        archive.record(DownloadRetryTraceEvent(
            traceID: traceID,
            kind: .attemptEnded,
            elapsedMilliseconds: 7,
            attemptID: attemptID,
            status: .failed,
            failureReason: .notMedia
        ))

        let data = try JSONEncoder().encode(archive)
        let decoded = try JSONDecoder().decode(DownloadRetryTraceArchive.self, from: data)

        #expect(decoded == archive)
        #expect(decoded.traces.first?.events.last?.attemptID == attemptID)
        #expect(decoded.traces.first?.events.last?.failureReason == .notMedia)
    }
}

@Suite struct DownloadRetryTraceStoreTests {
    @Test func fileStoreRoundTripsAndExcludesItsDirectoryFromBackup() throws {
        let root = FileManager.default.temporaryDirectory
            .appending(path: "retry-trace-\(UUID())", directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: root) }
        let fileURL = root.appending(path: "traces.json")
        let store = FileDownloadRetryTraceStore(fileURL: fileURL)
        var archive = DownloadRetryTraceArchive()
        archive.begin(
            traceID: UUID(), rowID: UUID(), status: .failed,
            failureReason: .transferFailed, startedAt: .now
        )

        try store.save(archive)

        #expect(try store.load() == archive)
        let values = try root.resourceValues(forKeys: [.isExcludedFromBackupKey])
        #expect(values.isExcludedFromBackup == true)
    }

    @Test func diagnosticsPersistEachAcceptedPhase() async throws {
        let store = MemoryDownloadRetryTraceStore()
        let start = Date(timeIntervalSince1970: 100)
        let diagnostics = DownloadRetryDiagnostics(store: store, now: { start })
        let rowID = UUID()
        let traceID = await diagnostics.begin(
            rowID: rowID, status: .failed, failureReason: .timedOut
        )

        await diagnostics.record(
            traceID: traceID,
            kind: .coordinatorReturned(.done),
            elapsedMilliseconds: 5
        )

        let persisted = store.load()
        #expect(persisted.traces.first?.rowID == rowID)
        #expect(persisted.traces.first?.events.last?.kind == .coordinatorReturned(.done))
    }

    @Test func corruptArchiveStartsEmptyAndDoesNotBlockRecording() async throws {
        let store = ThrowingReadDownloadRetryTraceStore()
        let diagnostics = DownloadRetryDiagnostics(store: store)

        _ = await diagnostics.begin(
            rowID: UUID(), status: .interrupted, failureReason: .transferInterrupted
        )

        #expect(await diagnostics.snapshot().traces.count == 1)
    }

    @Test("B-721: Beschädigte oder unbekannte Retry-Archive starten leer")
    func fileStoreIgnoresUnreadableAndUnknownArchives() async throws {
        let root = FileManager.default.temporaryDirectory
            .appending(path: "retry-trace-invalid-\(UUID())", directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: root) }
        let fileURL = root.appending(path: "traces.json")
        let store = FileDownloadRetryTraceStore(fileURL: fileURL)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)

        for invalidArchive in [Data("{".utf8), Data("{\"version\":2,\"traces\":[]}".utf8)] {
            try invalidArchive.write(to: fileURL, options: .atomic)
            let diagnostics = DownloadRetryDiagnostics(store: store)
            _ = await diagnostics.begin(
                rowID: UUID(), status: .failed, failureReason: .timedOut
            )
            #expect(await diagnostics.snapshot().traces.count == 1)
        }
    }

    @Test("B-721: Mehrere abgebrochene Spuren derselben Zeile bleiben nach Neustart geschlossen")
    func dismissedTracesForTheSameRowDoNotCrashLoading() async {
        let store = MemoryDownloadRetryTraceStore()
        let rowID = UUID()
        var archive = DownloadRetryTraceArchive()

        for elapsed in [1, 2] {
            let traceID = UUID()
            archive.begin(
                traceID: traceID, rowID: rowID, status: .failed,
                failureReason: .timedOut, startedAt: .now
            )
            archive.record(DownloadRetryTraceEvent(
                traceID: traceID, kind: .promptDismissed, elapsedMilliseconds: elapsed
            ))
        }
        store.save(archive)

        let diagnostics = DownloadRetryDiagnostics(store: store)
        #expect(await diagnostics.snapshot() == archive)
    }

    @Test("B-721: Die jüngste offene Spur derselben Zeile gewinnt nach Neustart")
    func newestOpenTraceWinsAfterLoading() async throws {
        let store = MemoryDownloadRetryTraceStore()
        let rowID = UUID()
        let olderTraceID = UUID()
        let newerTraceID = UUID()
        var archive = DownloadRetryTraceArchive()
        archive.begin(
            traceID: olderTraceID, rowID: rowID, status: .failed,
            failureReason: .timedOut, startedAt: .distantPast
        )
        archive.begin(
            traceID: newerTraceID, rowID: rowID, status: .failed,
            failureReason: .timedOut, startedAt: .now
        )
        store.save(archive)

        let diagnostics = DownloadRetryDiagnostics(store: store)
        await diagnostics.recordClaimed(snapshot(rowID: rowID))

        let reloaded = await diagnostics.snapshot()
        let older = try #require(reloaded.traces.first(where: { $0.traceID == olderTraceID }))
        let newer = try #require(reloaded.traces.first(where: { $0.traceID == newerTraceID }))
        #expect(older.events.map(\.kind) == [.buttonTapped])
        #expect(newer.events.map(\.kind) == [.buttonTapped, .attemptClaimed])
    }

    @Test("B-721: Abgebrochene Spuren werden nach Neustart keinem Claim zugeordnet")
    func dismissedTraceIsNotReactivatedAfterLoading() async {
        let store = MemoryDownloadRetryTraceStore()
        let rowID = UUID()
        let traceID = UUID()
        var archive = DownloadRetryTraceArchive()
        archive.begin(
            traceID: traceID, rowID: rowID, status: .failed,
            failureReason: .timedOut, startedAt: .now
        )
        archive.record(DownloadRetryTraceEvent(
            traceID: traceID, kind: .promptDismissed, elapsedMilliseconds: 1
        ))
        store.save(archive)

        let diagnostics = DownloadRetryDiagnostics(store: store)
        await diagnostics.recordClaimed(snapshot(rowID: rowID))

        let reloaded = await diagnostics.snapshot()
        #expect(reloaded.traces.first?.events.map(\.kind) == [.buttonTapped, .promptDismissed])
    }

    private func snapshot(rowID: UUID) -> DownloadSnapshot {
        let sourceID = UUID()
        let download = OfflineDownload(
            streamID: "stream", sourceID: sourceID, kind: .vod, displayTitle: "Titel"
        )
        download.id = rowID
        let attempt = DownloadAttempt(downloadID: rowID, status: .queued)
        attempt.download = download
        download.attempts = [attempt]
        download.currentAttemptID = attempt.attemptID
        return DownloadSnapshot(download, currentAttempt: attempt, attempts: [attempt])
    }
}

@Suite struct DownloadRetryCoordinatorTraceTests {
    @Test func acceptedRetryCapturesTheNewAttemptAndItsImmediateFailure() async throws {
        let diagnostics = DownloadRetryDiagnostics(store: MemoryDownloadRetryTraceStore())
        let harness = try DownloadHarness(retryDiagnostics: diagnostics)
        let run = Task { await harness.coordinator.run() }
        defer { harness.transport.finish(); run.cancel() }
        let row = try await harness.enqueue()
        await harness.sources.forget(row.sourceID!)
        await harness.coordinator.networkClassChanged(.unrestricted)
        await waitUntil("erster Fehlschlag") {
            (try? await harness.snapshot(row.id))?.status == .failed
        }
        let failed = try #require(try await harness.snapshot(row.id))
        let traceID = await diagnostics.begin(
            rowID: row.id, status: failed.status, failureReason: failed.failureReason
        )

        #expect(await harness.coordinator.retry(id: row.id, traceID: traceID) == .done)
        await waitUntil("zweiter Fehlschlag") {
            let snapshot = try? await harness.snapshot(row.id)
            return snapshot?.status == .failed && snapshot?.currentAttemptID != failed.currentAttemptID
        }

        let trace = try #require(
            await diagnostics.snapshot().traces.first(where: { $0.traceID == traceID })
        )
        #expect(trace.events.contains { $0.kind == .retryAccepted && $0.status == .queued })
        #expect(trace.events.contains { $0.kind == .attemptClaimed && $0.attemptID != nil })
        #expect(trace.events.contains {
            $0.kind == .attemptEnded && $0.status == .failed
                && $0.failureReason == .sourceUnavailable
        })
    }
}

private struct ThrowingReadDownloadRetryTraceStore: DownloadRetryTraceStoring {
    struct Broken: Error {}
    func load() throws -> DownloadRetryTraceArchive { throw Broken() }
    func save(_ archive: DownloadRetryTraceArchive) {}
}
