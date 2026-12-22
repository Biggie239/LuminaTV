import Foundation
import SwiftData
import Synchronization
import Testing
import IPTVModels
@testable import IPTVSync
@testable import IPTVDownloads

/// Test-Hilfsüberladungen für bestehende ungesperrte `IPTVDownloadsTests`: im Produktionscode bleibt
/// `lockBox` ein Pflichtparameter ohne Vorgabewert.
extension DownloadCoordinator {
    @discardableResult
    func requestDownload(_ request: DownloadRequest) async throws -> DownloadSnapshot {
        guard let snapshot = try await requestDownload(request, lockBox: ContentLockSnapshotBox(.off)) else {
            throw DownloadRegistryError.invalidCurrentAttempt
        }
        return snapshot
    }

    func retry(id: UUID, traceID: UUID? = nil) async -> DownloadActionOutcome {
        await retry(id: id, allowsCellular: false, traceID: traceID, lockBox: ContentLockSnapshotBox(.off))
    }
}

private final class DownloadLockLatch: Sendable {
    private let semaphore = DispatchSemaphore(value: 0)
    func open() { semaphore.signal() }
    func wait(timeout: TimeInterval = 5) -> Bool {
        semaphore.wait(timeout: .now() + timeout) == .success
    }
}

private actor DownloadGateSignal {
    private var isOpen = false
    private var waiters: [CheckedContinuation<Void, Never>] = []

    func open() {
        guard !isOpen else { return }
        isOpen = true
        let current = waiters
        waiters.removeAll()
        for waiter in current { waiter.resume() }
    }

    func wait() async {
        guard !isOpen else { return }
        await withCheckedContinuation { waiters.append($0) }
    }
}

/// B-933 PR 2: Sperrordnung für `DownloadRegistry.enqueueGuarded` und atomaren `retryGuarded`.
@Suite(.serialized) struct DownloadLockOrderTests {
    private func makeFixture(
        streamID: String = "film-1",
        groupTitle: String? = "Ab 18",
        seedChannel: Bool = true
    ) async throws -> (container: ModelContainer, sourceID: UUID) {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let sourceID = try await SourceRepository.make(modelContainer: container)
            .add(kind: .m3uURL, displayName: "Download-Quelle")
        if seedChannel {
            let context = ModelContext(container)
            context.insert(CachedChannel(
                streamID: streamID, name: "Testfilm",
                groupTitle: groupTitle, kind: .vod, sourceID: sourceID
            ))
            try context.save()
        }
        return (container, sourceID)
    }

    private func enforcedBox(
        sourceID: UUID, kind: ChannelKind = .vod, groupTitle: String?
    ) throws -> ContentLockSnapshotBox {
        let list = try #require(ContentLockList(
            lockedGroups: [HiddenGroupKey(sourceID: sourceID, kind: kind, groupTitle: groupTitle)]
        ))
        return ContentLockSnapshotBox(.enforced(list))
    }

    private func request(
        streamID: String = "film-1",
        sourceID: UUID,
        groupTitle: String? = "Ab 18",
        allowsCellular: Bool = false
    ) -> DownloadRequest {
        DownloadRequest(
            streamID: streamID, sourceID: sourceID, kind: .vod,
            displayTitle: "Testfilm", allowsCellular: allowsCellular,
            groupTitle: groupTitle
        )
    }

    // MARK: - Enqueue

    @Test func enqueueLehntGesperrtenUndFehlendenFilmAbUndErlaubtFreien() async throws {
        let (container, sourceID) = try await makeFixture(streamID: "gesperrt", groupTitle: "Ab 18")
        let context = ModelContext(container)
        context.insert(CachedChannel(
            streamID: "frei", name: "Freier Film", groupTitle: "Action", kind: .vod, sourceID: sourceID
        ))
        try context.save()

        let box = try enforcedBox(sourceID: sourceID, groupTitle: "Ab 18")
        let registry = DownloadRegistry(modelContainer: container)

        #expect(try await registry.enqueueGuarded(
            request(streamID: "gesperrt", sourceID: sourceID, groupTitle: "Ab 18"), lockBox: box
        ) == nil)
        // Neuer Download ohne Katalogzeile und ohne Gruppe: fail-closed (allowsMissingRow == false).
        #expect(try await registry.enqueueGuarded(
            request(streamID: "unbekannt", sourceID: sourceID, groupTitle: nil), lockBox: box
        ) == nil)

        let allowed = try await registry.enqueueGuarded(
            request(streamID: "frei", sourceID: sourceID, groupTitle: "Action"), lockBox: box
        )
        #expect(allowed?.streamID == "frei")
        #expect(try await registry.all().count == 1)
    }

    @Test func enqueueBeiLockEverythingLehntAbUndBeiUnlockedErlaubt() async throws {
        let (container, sourceID) = try await makeFixture()
        let registry = DownloadRegistry(modelContainer: container)

        #expect(try await registry.enqueueGuarded(
            request(sourceID: sourceID), lockBox: ContentLockSnapshotBox(.lockEverything)
        ) == nil)
        #expect(try await registry.all().isEmpty)

        let saved = try await registry.enqueueGuarded(
            request(sourceID: sourceID), lockBox: ContentLockSnapshotBox(.unlocked)
        )
        #expect(saved?.streamID == "film-1")
    }

    @Test func enqueueLehntBeiSperrwechselZwischenUrteilUndSpeichernAb() async throws {
        let (container, sourceID) = try await makeFixture()
        let box = ContentLockSnapshotBox(.off)
        let reachedBeforeWrite = DownloadLockLatch()
        let lockPublished = DownloadLockLatch()
        let waitedCleanly = Mutex(false)
        let lockedSnapshot = try enforcedBox(sourceID: sourceID, groupTitle: "Ab 18").snapshot

        let enqueueTask = Task.detached {
            let registry = DownloadRegistry(modelContainer: container)
            let probe = DownloadRegistry.LockOrderProbe(beforeOrderedWrite: {
                reachedBeforeWrite.open()
                waitedCleanly.withLock { $0 = lockPublished.wait() }
            })
            return try await DownloadRegistry.LockOrderProbe.$current.withValue(probe) {
                try await registry.enqueueGuarded(
                    DownloadRequest(streamID: "film-1", sourceID: sourceID, kind: .vod, displayTitle: "Testfilm", groupTitle: "Ab 18"),
                    lockBox: box
                )
            }
        }

        defer { lockPublished.open() }
        #expect(reachedBeforeWrite.wait())
        await MainActor.run { box.store(lockedSnapshot) }
        lockPublished.open()

        #expect(try await enqueueTask.value == nil)
        #expect(waitedCleanly.withLock { $0 })
        #expect(try await DownloadRegistry(modelContainer: container).all().isEmpty)
    }

    @Test func enqueueWirftBeiAbgebrochenemResetWaehrendKatalogsprung() async throws {
        let (container, sourceID) = try await makeFixture(streamID: "frei", groupTitle: "Action")
        let box = try enforcedBox(sourceID: sourceID, groupTitle: "Ab 18")
        let registry = DownloadRegistry(modelContainer: container)
        let gate = ActivityQuiesce()
        let probe = DownloadRegistry.LockOrderProbe(beforeCatalogBracket: {
            gate.engage(.resetInProgress)
            gate.release()
        })

        await ActivityQuiesce.$current.withValue(gate) {
            await DownloadRegistry.LockOrderProbe.$current.withValue(probe) {
                await #expect(throws: ActivityQuiesced(reason: .resetInProgress)) {
                    _ = try await registry.enqueueGuarded(
                        request(streamID: "frei", sourceID: sourceID, groupTitle: "Action"), lockBox: box
                    )
                }
            }
        }
        #expect(try await registry.all().isEmpty)
    }

    @Test func laufenderKatalogimportLehntEnqueueUndRetrySofortAb() async throws {
        let (container, sourceID) = try await makeFixture(streamID: "frei", groupTitle: "Action")
        let registry = DownloadRegistry(modelContainer: container)
        let row = try await registry.enqueue(
            streamID: "alt", sourceID: sourceID, kind: .vod, displayTitle: "Alt",
            allowsCellular: false, groupTitle: "Action"
        )
        let attemptID = UUID()
        _ = try await registry.apply(.claimed(attemptID: attemptID), to: row.id)
        _ = try await registry.apply(.transferFailed(attemptID: attemptID, reason: .networkUnavailable), to: row.id)

        let box = try enforcedBox(sourceID: sourceID, groupTitle: "Ab 18")
        let gateAcquired = DownloadGateSignal()
        let releaseGate = DownloadGateSignal()
        let importer = Task {
            try await SourceWriteGate.withExclusiveAccess(sourceID: sourceID, on: .shared) {
                await gateAcquired.open()
                await releaseGate.wait()
            }
        }
        await gateAcquired.wait()

        let timedOut = Mutex(false)
        let watchdog = Task {
            try? await Task.sleep(for: .seconds(5))
            if !Task.isCancelled {
                timedOut.withLock { $0 = true }
                await releaseGate.open()
            }
        }
        defer {
            watchdog.cancel()
            Task { await releaseGate.open() }
        }

        #expect(try await registry.enqueueGuarded(
            request(streamID: "frei", sourceID: sourceID, groupTitle: "Action"), lockBox: box
        ) == nil)
        let retryResult = try await registry.retryGuarded(id: row.id, allowsCellular: true, lockBox: box)
        #expect(retryResult.accepted == false)
        #expect(try await registry.download(id: row.id)?.allowsCellular == false)

        watchdog.cancel()
        #expect(timedOut.withLock { $0 } == false, "Sofortversuch darf nicht auf laufenden Import warten")

        await releaseGate.open()
        try await importer.value
    }

    // MARK: - Atomarer Retry

    @Test func retryHebtMobilfunkUndStatusAtomarUndLehntBeiSperreKomplettAb() async throws {
        let (container, sourceID) = try await makeFixture(streamID: "film-1", groupTitle: "Ab 18")
        let registry = DownloadRegistry(modelContainer: container)
        let row = try await registry.enqueue(
            streamID: "film-1", sourceID: sourceID, kind: .vod, displayTitle: "Film",
            allowsCellular: false, groupTitle: "Ab 18"
        )
        let attemptID = UUID()
        _ = try await registry.apply(.claimed(attemptID: attemptID), to: row.id)
        _ = try await registry.apply(.transferFailed(attemptID: attemptID, reason: .networkUnavailable), to: row.id)

        // Gesperrt: weder Status noch allowsCellular dürfen sich ändern.
        let lockedBox = try enforcedBox(sourceID: sourceID, groupTitle: "Ab 18")
        let denied = try await registry.retryGuarded(id: row.id, allowsCellular: true, lockBox: lockedBox)
        #expect(denied.accepted == false)
        let afterDenied = try #require(await registry.download(id: row.id))
        #expect(afterDenied.status == .failed)
        #expect(afterDenied.allowsCellular == false)

        // Entsperrt: Status und allowsCellular wechseln atomar in einem Schritt.
        let accepted = try await registry.retryGuarded(
            id: row.id, allowsCellular: true, lockBox: ContentLockSnapshotBox(.unlocked)
        )
        #expect(accepted.accepted == true)
        let afterAccepted = try #require(await registry.download(id: row.id))
        #expect(afterAccepted.status == .queued)
        #expect(afterAccepted.allowsCellular == true)
    }

    @Test func retryAendertAllowsCellularNichtWennZeileNichtWiederholbarIst() async throws {
        let (container, sourceID) = try await makeFixture(streamID: "film-1", groupTitle: "Action")
        let registry = DownloadRegistry(modelContainer: container)
        let row = try await registry.enqueue(
            streamID: "film-1", sourceID: sourceID, kind: .vod, displayTitle: "Film",
            allowsCellular: false, groupTitle: "Action"
        )
        // Zeile ist noch `.queued` (nicht wiederholbar) — allowsCellular darf nicht angehoben werden.
        let result = try await registry.retryGuarded(
            id: row.id, allowsCellular: true, lockBox: ContentLockSnapshotBox(.off)
        )
        #expect(result.accepted == false)
        #expect(try await registry.download(id: row.id)?.allowsCellular == false)
    }
}

extension DownloadLockOrderTests {
    @Test func retryBestehenderZeileOhneKatalogUndGruppeBleibtWieListeErlaubt() async throws {
        let (container, sourceID) = try await makeFixture(seedChannel: false)
        let registry = DownloadRegistry(modelContainer: container)
        let row = try await registry.enqueue(
            streamID: "alter-download", sourceID: sourceID, kind: .vod, displayTitle: "Alt",
            allowsCellular: false, groupTitle: nil
        )
        let attemptID = UUID()
        _ = try await registry.apply(.claimed(attemptID: attemptID), to: row.id)
        _ = try await registry.apply(.transferFailed(attemptID: attemptID, reason: .networkUnavailable), to: row.id)

        let box = try enforcedBox(sourceID: sourceID, groupTitle: "Ab 18")
        let result = try await registry.retryGuarded(id: row.id, allowsCellular: true, lockBox: box)
        #expect(result.accepted == true)
        #expect(try await registry.download(id: row.id)?.allowsCellular == true)
    }

    @Test func retryLehntBeiSperrwechselZwischenUrteilUndSpeichernAb() async throws {
        let (container, sourceID) = try await makeFixture(groupTitle: "Ab 18")
        let registry = DownloadRegistry(modelContainer: container)
        let row = try await registry.enqueue(
            streamID: "movie-1", sourceID: sourceID, kind: .vod, displayTitle: "Film",
            allowsCellular: false, groupTitle: "Ab 18"
        )
        let attemptID = UUID()
        _ = try await registry.apply(.claimed(attemptID: attemptID), to: row.id)
        _ = try await registry.apply(.transferFailed(attemptID: attemptID, reason: .networkUnavailable), to: row.id)

        let box = try enforcedBox(sourceID: sourceID, groupTitle: "Andere Gruppe")
        let lockedSnapshot = try enforcedBox(sourceID: sourceID, groupTitle: "Ab 18").snapshot
        let reachedBeforeWrite = DownloadLockLatch()
        let lockPublished = DownloadLockLatch()
        let waitedCleanly = Mutex(false)

        let retryTask = Task.detached {
            let worker = DownloadRegistry(modelContainer: container)
            let probe = DownloadRegistry.LockOrderProbe(beforeOrderedWrite: {
                reachedBeforeWrite.open()
                waitedCleanly.withLock { $0 = lockPublished.wait() }
            })
            return try await DownloadRegistry.LockOrderProbe.$current.withValue(probe) {
                try await worker.retryGuarded(id: row.id, allowsCellular: true, lockBox: box)
            }
        }

        defer { lockPublished.open() }
        #expect(reachedBeforeWrite.wait())
        await MainActor.run { box.store(lockedSnapshot) }
        lockPublished.open()

        let result = try await retryTask.value
        #expect(waitedCleanly.withLock { $0 })
        #expect(result.accepted == false)
        let after = try #require(try await registry.download(id: row.id))
        #expect(after.status == .failed)
        #expect(after.allowsCellular == false)
    }

    @Test func retryWirftBeiAbgebrochenemResetWaehrendKatalogsprung() async throws {
        let (container, sourceID) = try await makeFixture(groupTitle: "Filme")
        let registry = DownloadRegistry(modelContainer: container)
        let row = try await registry.enqueue(
            streamID: "movie-1", sourceID: sourceID, kind: .vod, displayTitle: "Film",
            allowsCellular: false, groupTitle: "Filme"
        )
        let attemptID = UUID()
        _ = try await registry.apply(.claimed(attemptID: attemptID), to: row.id)
        _ = try await registry.apply(.transferFailed(attemptID: attemptID, reason: .networkUnavailable), to: row.id)

        let gate = ActivityQuiesce()
        let box = try enforcedBox(sourceID: sourceID, groupTitle: "Ab 18")
        let probe = DownloadRegistry.LockOrderProbe(beforeCatalogBracket: {
            gate.engage(.resetInProgress)
            gate.release()
        })
        await #expect(throws: ActivityQuiesced(reason: .resetInProgress)) {
            try await ActivityQuiesce.$current.withValue(gate) {
                try await DownloadRegistry.LockOrderProbe.$current.withValue(probe) {
                    _ = try await registry.retryGuarded(id: row.id, allowsCellular: true, lockBox: box)
                }
            }
        }
        let after = try #require(try await registry.download(id: row.id))
        #expect(after.status == .failed)
        #expect(after.allowsCellular == false)
    }

    @Test func enableCellularIfPresentLegtEntfernteZeileNichtNeuAn() async throws {
        let (container, sourceID) = try await makeFixture(seedChannel: false)
        let registry = DownloadRegistry(modelContainer: container)
        let waiting = try await registry.enqueue(
            streamID: "wait-1", sourceID: sourceID, kind: .vod, displayTitle: "Wartend",
            allowsCellular: false, groupTitle: "Filme"
        )
        try await registry.enableCellularIfPresent(id: waiting.id)
        #expect(try await registry.download(id: waiting.id)?.allowsCellular == true)

        let missingID = UUID()
        try await registry.enableCellularIfPresent(id: missingID)
        #expect(try await registry.download(id: missingID) == nil)
        #expect(try await registry.all().count == 1)
    }

    @Test func enqueueLehntGesperrteXtreamFolgeUeberElternserieAb() async throws {
        let (container, sourceID) = try await makeFixture(seedChannel: false)
        let ctx = ModelContext(container)
        ctx.insert(CachedChannel(
            streamID: "series-18", name: "Serie", groupTitle: "Ab 18",
            kind: .series, sourceID: sourceID
        ))
        try ctx.save()

        let registry = DownloadRegistry(modelContainer: container)
        let box = try enforcedBox(sourceID: sourceID, kind: .series, groupTitle: "Ab 18")
        let request = DownloadRequest(
            streamID: "ep-1", sourceID: sourceID, kind: .series,
            displayTitle: "Serie — Folge 1", episodeSeriesTitle: "Serie",
            groupTitle: "Ab 18", parentSeriesStreamID: "series-18"
        )
        let result = try await registry.enqueueGuarded(request, lockBox: box)
        #expect(result == nil)
        #expect(try await registry.all().isEmpty)
    }
}
