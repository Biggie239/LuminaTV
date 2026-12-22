import Foundation
import SwiftData
import Synchronization
import Testing
import IPTVModels
@testable import IPTVSync

/// B-933 PR 1: Katalogklammer gegen parallelen Katalogimport (`replaceChannels`),
/// ohne blockierendes Warten auf dem Cooperative-Thread-Pool und mit Schutz gegen hängende Besetzt-Regressionen.
@Suite(.serialized) struct FavoriteLockCatalogOrderTests {
    private actor GateSignal {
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

    private func makeSource(in container: ModelContainer) async throws -> UUID {
        try await SourceRepository.make(modelContainer: container)
            .add(kind: .m3uURL, displayName: "Katalog-Testquelle")
    }

    private func enforcedSnapshot(
        sourceID: UUID, kind: ChannelKind, groupTitle: String?
    ) throws -> ContentLockSnapshot {
        let list = try #require(ContentLockList(
            lockedGroups: [HiddenGroupKey(sourceID: sourceID, kind: kind, groupTitle: groupTitle)]
        ))
        return .enforced(list)
    }

    private func favoriteCount(in container: ModelContainer) throws -> Int {
        try ModelContext(container).fetchCount(FetchDescriptor<FavoriteChannel>())
    }

    @Test func laufenderKatalogimportLehntAlleVierWegeUnterSperreSofortAb() async throws {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let sourceID = try await makeSource(in: container)
        let context = ModelContext(container)
        context.insert(CachedChannel(
            streamID: "42", name: "Freier Film", groupTitle: "Action", kind: .vod, sourceID: sourceID
        ))
        try context.save()

        let vodBox = ContentLockSnapshotBox(try enforcedSnapshot(sourceID: sourceID, kind: .vod, groupTitle: "Ab 18"))
        let seriesBox = ContentLockSnapshotBox(try enforcedSnapshot(sourceID: sourceID, kind: .series, groupTitle: "Ab 18"))
        let repo = FavoriteRepository.make(modelContainer: container)

        // Katalog-Tor (`.shared`) nicht-blockierend belegen; ein Zeitwächter gibt es nach 5 s frei,
        // damit eine Regression auf wartenden Erwerb nicht hängt, sondern am Flag sichtbar scheitert.
        let gateAcquired = GateSignal()
        let releaseGate = GateSignal()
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

        #expect(try await repo.toggle(channelStreamID: "42", sourceID: sourceID, kind: .vod, lockBox: vodBox) == false)
        #expect(try await repo.setFavorite(
            channelStreamID: "42", sourceID: sourceID, kind: .vod, favorite: true, lockBox: vodBox
        ) == .declined)
        #expect(try await repo.toggleSeries(
            sourceID: sourceID, groupTitle: "Action", seriesKey: "dark", lockBox: seriesBox
        ) == false)
        #expect(try await repo.setSeriesFavorite(
            sourceID: sourceID, groupTitle: "Action", seriesKey: "dark", favorite: true, lockBox: seriesBox
        ) == .declined)

        watchdog.cancel()
        #expect(timedOut.withLock { $0 } == false, "Sofortversuch muss ohne Warten zurückkehren")
        #expect(await SourceWriteGate.shared.state(sourceID: sourceID).waiting == 0)
        #expect(try favoriteCount(in: container) == 0)

        await releaseGate.open()
        try await importer.value
    }

    @Test func generationWechselVonFreiAufGesperrtGreiftAmSchreibpunkt() async throws {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let sourceID = try await makeSource(in: container)
        let cache = await ChannelCacheRepository.makeBackground(modelContainer: container)

        // Generation A: Stream "42" liegt in der freien Gruppe "Action".
        try await cache.replaceChannels(
            sourceID: sourceID, kind: .vod,
            [CachedChannelDTO(streamID: "42", name: "Film", groupTitle: "Action", kind: .vod)]
        )

        let box = ContentLockSnapshotBox(try enforcedSnapshot(sourceID: sourceID, kind: .vod, groupTitle: "Ab 18"))
        let repo = FavoriteRepository.make(modelContainer: container)

        // Unter Generation A ist Stream "42" frei: Hinzufügen gelingt über die Katalogklammer.
        let sawCatalogStep = Mutex(false)
        let probe = FavoriteRepository.SingleFavoriteProbe(beforeCatalogBracket: {
            sawCatalogStep.withLock { $0 = true }
        })
        let added = try await FavoriteRepository.SingleFavoriteProbe.$current.withValue(probe) {
            try await repo.setFavorite(
                channelStreamID: "42", sourceID: sourceID, kind: .vod, favorite: true, lockBox: box
            )
        }
        #expect(added == .applied)
        #expect(sawCatalogStep.withLock { $0 } == true)
        #expect(try favoriteCount(in: container) == 1)

        // Generation B: Stream "42" wechselt in die bereits gesperrte Gruppe "Ab 18", obwohl die
        // Sperrliste in `box` unverändert bleibt (Revision bleibt gleich).
        try await cache.replaceChannels(
            sourceID: sourceID, kind: .vod,
            [CachedChannelDTO(streamID: "42", name: "Film", groupTitle: "Ab 18", kind: .vod)]
        )

        #expect(try await repo.setFavorite(
            channelStreamID: "42", sourceID: sourceID, kind: .vod, favorite: false, lockBox: box
        ) == .declined)
        #expect(try await repo.toggle(
            channelStreamID: "42", sourceID: sourceID, kind: .vod, lockBox: box
        ) == true)
        #expect(try favoriteCount(in: container) == 1)
    }
}
